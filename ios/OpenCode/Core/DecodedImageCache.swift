import CryptoKit
import Dependencies
import ImageIO
import Synchronization
import UIKit

/// Bounds concurrent off-main-actor thumbnail decodes so a large mosaic cannot
/// stampede the cooperative thread pool. Waiters cancelled while queued drop
/// out immediately without occupying a slot.
nonisolated final class ThumbnailDecodeLimiter: Sendable {
  static let defaultMaxConcurrent = 4
  let maxConcurrent: Int

  private struct Waiter: Sendable {
    let id: UInt64
    let continuation: CheckedContinuation<Bool, Never>
  }

  private struct State: Sendable {
    var active = 0
    var nextWaiterID: UInt64 = 0
    var waiters: [Waiter] = []
  }

  private let state = Mutex(State())

  init(maxConcurrent: Int = defaultMaxConcurrent) {
    self.maxConcurrent = max(1, maxConcurrent)
  }

  /// Acquires one decode slot, returning `false` if cancelled before starting.
  func acquire() async -> Bool {
    if Task.isCancelled { return false }
    let waiterID: UInt64? = state.withLock { state -> UInt64? in
      if state.active < maxConcurrent {
        state.active += 1
        return nil
      }
      state.nextWaiterID &+= 1
      return state.nextWaiterID
    }
    guard let waiterID else { return true }

    return await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        let immediate: Bool? = state.withLock { state -> Bool? in
          if Task.isCancelled { return false }
          if state.active < maxConcurrent {
            state.active += 1
            return true
          }
          state.waiters.append(Waiter(id: waiterID, continuation: continuation))
          return nil
        }
        if let immediate {
          continuation.resume(returning: immediate)
        }
      }
    } onCancel: {
      let cancelled: CheckedContinuation<Bool, Never>? = state.withLock { state -> CheckedContinuation<Bool, Never>? in
        guard let index = state.waiters.firstIndex(where: { $0.id == waiterID }) else { return nil }
        return state.waiters.remove(at: index).continuation
      }
      cancelled?.resume(returning: false)
    }
  }

  func release() {
    let next: CheckedContinuation<Bool, Never>? = state.withLock { state in
      if !state.waiters.isEmpty {
        return state.waiters.removeFirst().continuation
      }
      state.active = max(0, state.active - 1)
      return nil
    }
    next?.resume(returning: true)
  }

  /// Runs `work` on the global concurrent executor while holding one decode
  /// slot, returning `nil` if cancelled before starting.
  @concurrent
  func withSlot<T: Sendable>(_ work: @Sendable () -> T?) async -> T? {
    guard await acquire() else { return nil }
    defer { release() }
    guard !Task.isCancelled else { return nil }
    return work()
  }
}

/// A hard retained-pixel bound (NSCache.totalCostLimit is advisory). Originals
/// retain their resolution for zoom/export; an image larger than the budget is
/// returned to its visible owner but never retained by this cache.
nonisolated final class DecodedImageCache: Sendable {
  static let defaultByteLimit = 48 * 1024 * 1024
  static let defaultHeaderSizeLimit = 512
  let byteLimit: Int
  let decodeLimiter = ThumbnailDecodeLimiter()
  private struct Entry: Sendable {
    let image: UIImage
    let bytes: Int
  }
  private struct State: Sendable {
    var entries: [String: Entry] = [:]
    var order: [String] = []
    var bytes = 0
    var headerSizes: [String: CGSize] = [:]
    var headerOrder: [String] = []
  }
  private let state = Mutex(State())
  private let memoryWarning = MemoryWarningObserver()

  init(byteLimit: Int = defaultByteLimit) {
    self.byteLimit = max(0, byteLimit)
    memoryWarning.start { [weak self] in self?.state.withLock { $0 = State() } }
  }
  var retainedBytes: Int { state.withLock { $0.bytes } }

  static func pixelBytes(_ image: UIImage) -> Int {
    guard let cg = image.cgImage else { return Int.max }
    let cost = cg.bytesPerRow.multipliedReportingOverflow(by: cg.height)
    return cost.overflow ? Int.max : cost.partialValue
  }

  private func key(_ source: String) -> String {
    // Data URLs must not become multi-megabyte dictionary keys.
    SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  func image(forKey source: String) -> UIImage? {
    let key = key(source)
    return state.withLock {
      guard let entry = $0.entries[key] else { return nil }
      $0.order.removeAll { $0 == key }
      $0.order.append(key)
      return entry.image
    }
  }

  func insert(_ image: UIImage, forKey source: String) {
    let key = key(source)
    let bytes = Self.pixelBytes(image)
    state.withLock {
      if let previous = $0.entries.removeValue(forKey: key) { $0.bytes -= previous.bytes }
      $0.order.removeAll { $0 == key }
      guard bytes > 0, bytes <= byteLimit else { return }
      while $0.bytes > byteLimit - bytes || $0.order.count >= 64 {
        let oldest = $0.order.removeFirst()
        if let old = $0.entries.removeValue(forKey: oldest) { $0.bytes -= old.bytes }
      }
      $0.entries[key] = Entry(image: image, bytes: bytes)
      $0.order.append(key)
      $0.bytes += bytes
    }
  }

  func headerSize(forKey source: String) -> CGSize? {
    let key = key(source)
    return state.withLock {
      guard let size = $0.headerSizes[key] else { return nil }
      $0.headerOrder.removeAll { $0 == key }
      $0.headerOrder.append(key)
      return size
    }
  }

  func insertHeaderSize(_ size: CGSize, forKey source: String) {
    guard size.width > 0, size.height > 0 else { return }
    let key = key(source)
    state.withLock {
      $0.headerOrder.removeAll { $0 == key }
      while $0.headerOrder.count >= Self.defaultHeaderSizeLimit {
        let oldest = $0.headerOrder.removeFirst()
        $0.headerSizes.removeValue(forKey: oldest)
      }
      $0.headerSizes[key] = size
      $0.headerOrder.append(key)
    }
  }
}

/// ImageIO decodes that hand back bitmap-backed images, so Core Animation
/// never decompresses them on the main thread at commit, sized for where they
/// show instead of at full resolution.
nonisolated enum ImageDownsampling {
  /// An inline thumbnail is at most this many pixels on its long edge…
  static let thumbnailLongEdge = 1600
  /// …unless that leaves the short edge under this many, so a square
  /// fill crop of a tall or wide image stays sharp.
  static let thumbnailShortEdge = 800
  /// A multi-image mosaic tile thumbnail is at most this many pixels on its
  /// long edge (~1 MB RGBA for a 1440×900 screenshot instead of ~5 MB), so
  /// large grids fit inside `DecodedImageCache.defaultByteLimit`.
  static let mosaicThumbnailLongEdge = 640
  /// The proportional short-edge floor for mosaic tiles (clamped so extreme
  /// aspect ratios never exceed `thumbnailLongEdge` pixels on the long edge).
  static let mosaicThumbnailShortEdge = 320
  /// The full-screen file viewer decodes at most this many pixels (64 MB).
  static let viewerMaxPixels = 16_000_000

  /// A transcript or composer thumbnail. Its point size is the original's,
  /// so layouts, aspect ratios and zoom flights are unchanged; only the
  /// pixels behind it are fewer.
  static func thumbnail(
    _ data: Data,
    maxLongEdge: Int = thumbnailLongEdge,
    minShortEdge: Int? = nil,
    clampLongEdge: Int? = nil
  ) -> UIImage? {
    guard maxLongEdge > 0,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let (width, height) = pixelSize(source)
    else { return nil }
    let long = max(width, height), short = min(width, height)
    let resolvedMinShort = minShortEdge
      ?? (maxLongEdge == thumbnailLongEdge ? thumbnailShortEdge : min(maxLongEdge / 2, thumbnailShortEdge))
    let keepsShortEdge = resolvedMinShort > 0
      ? Int((Double(resolvedMinShort) * Double(long) / Double(short)).rounded(.up))
      : 0
    var target = max(maxLongEdge, keepsShortEdge)
    if let clampLongEdge, clampLongEdge >= maxLongEdge {
      target = min(target, clampLongEdge)
    }
    target = min(long, target)
    guard let image = decode(source, maxPixelSize: target) else { return nil }
    // Fewer pixels per point (a scale under 1) keeps the original's size.
    let scale = CGFloat(max(image.width, image.height)) / CGFloat(long)
    return UIImage(cgImage: image, scale: scale, orientation: .up)
  }

  /// A tile thumbnail for a multi-image `ToolImageMosaic` grid.
  static func mosaicThumbnail(_ data: Data) -> UIImage? {
    thumbnail(
      data,
      maxLongEdge: mosaicThumbnailLongEdge,
      minShortEdge: mosaicThumbnailShortEdge,
      clampLongEdge: thumbnailLongEdge
    )
  }

  /// A file for the full-screen viewer, at most `maxPixels` in area. Its
  /// pixels set how far it zooms, so only very large images change.
  static func viewerImage(contentsOf url: URL, maxPixels: Int = viewerMaxPixels) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let (width, height) = pixelSize(source)
    else { return nil }
    let area = Double(width) * Double(height)
    let factor = min(1, (Double(maxPixels) / area).squareRoot())
    let target = max(1, Int((Double(max(width, height)) * factor).rounded(.down)))
    return decode(source, maxPixelSize: target).map { UIImage(cgImage: $0) }
  }

  /// The stored pixel size from the header, before EXIF orientation (a
  /// decoded original's `cgImage` size), without decoding.
  static func pixelSize(of data: Data) -> CGSize? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let (width, height) = pixelSize(source)
    else { return nil }
    return CGSize(width: width, height: height)
  }

  /// The display pixel size from the header, with EXIF orientation applied,
  /// without decoding any pixels.
  static func displayPixelSize(of data: Data) -> CGSize? {
    guard !data.isEmpty,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetCount(source) > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
          let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
          width > 0, height > 0
    else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    // 5–8 are the quarter turns: the picture shows rotated.
    return (5...8).contains(orientation)
      ? CGSize(width: height, height: width)
      : CGSize(width: width, height: height)
  }

  private static func pixelSize(_ source: CGImageSource) -> (Int, Int)? {
    guard CGImageSourceGetCount(source) > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0, height > 0
    else { return nil }
    return (width, height)
  }

  private static func decode(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}

nonisolated private enum TranscriptImageCacheKey: DependencyKey {
  static let liveValue = DecodedImageCache()
  static var testValue: DecodedImageCache { DecodedImageCache() }
}

nonisolated extension DependencyValues {
  /// Markdown and attachment caches share one decoded-pixel budget.
  var transcriptImageCache: DecodedImageCache {
    get { self[TranscriptImageCacheKey.self] }
    set { self[TranscriptImageCacheKey.self] = newValue }
  }
}
