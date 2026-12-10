import CoreGraphics
import Darwin
import Foundation
import ImageIO
import RuneBridge
import Synchronization
import UniformTypeIdentifiers

/// Hardened Display P3 SVG rasterizer backed by `resvg` / `usvg` 0.50 (`RuneKit.xcframework`).
///
/// Every Rust FFI call executes on a bounded worker pool (max 4 concurrent) of 4 MiB-stack
/// `pthread`s so deep SVG parsing/rendering never runs on 512 KiB Swift cooperative pool or GCD
/// stacks. Zero network, filesystem, or JavaScript access.
public enum RuneSVGEngine {
    public struct Rendered: @unchecked Sendable {
        public let cgImage: CGImage
        public let isCrispEdges: Bool
        public let isThemeAdaptive: Bool
        public let intrinsicPixelSize: CGSize

        public init(
            cgImage: CGImage,
            isCrispEdges: Bool,
            isThemeAdaptive: Bool,
            intrinsicPixelSize: CGSize
        ) {
            self.cgImage = cgImage
            self.isCrispEdges = isCrispEdges
            self.isThemeAdaptive = isThemeAdaptive
            self.intrinsicPixelSize = intrinsicPixelSize
        }
    }

    private static let displayP3Space: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private static let workerPool = SVGWorkerPool(workerCount: 4, stackSize: 4 * 1024 * 1024)

    /// Synchronously rasterizes UTF-8 SVG `data` into a Display P3 premultiplied RGBA8 `CGImage`.
    ///
    /// - Parameters:
    ///   - data: Raw SVG bytes (max 2 MiB enforced by the Rust bridge).
    ///   - maxSide: Maximum pixel width or height (clamped to `1...4096`). Ignored in favor of
    ///     exact `1x` integer `viewBox` dimensions when `isCrispEdges` is detected (`<= 32x32`).
    ///   - dark: Appearance evaluated for `@media (prefers-color-scheme: dark|light)` rules.
    /// - Returns: Decoded `Rendered` output tagged with `CGColorSpace.displayP3`, or `nil` on
    ///   invalid input, budget violation, or blank output.
    public nonisolated static func rasterize(
        data: Data,
        maxSide: Int,
        dark: Bool = false
    ) -> Rendered? {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024, maxSide > 0 else { return nil }
        let clampedSide = UInt32(min(max(maxSide, 1), 4096))
        return workerPool.rasterize(data: data, maxSide: clampedSide, dark: dark)
    }

    /// Suspends cooperative tasks while the bounded, large-stack workers render.
    public nonisolated static func rasterizeAsync(
        data: Data, maxSide: Int, dark: Bool = false
    ) async -> Rendered? {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024, maxSide > 0 else { return nil }
        return await withCheckedContinuation { continuation in
            workerPool.submit(data: data, maxSide: UInt32(min(maxSide, 4096)), dark: dark) {
                continuation.resume(returning: $0)
            }
        }
    }

    fileprivate nonisolated static func rasterizeOnWorker(
        data: Data,
        maxSide: UInt32,
        dark: Bool
    ) -> Rendered? {
        let result: RuneSVGRenderResult = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return RuneSVGRenderResult(
                    rgba_ptr: nil,
                    rgba_len: 0,
                    width: 0,
                    height: 0,
                    intrinsic_width: 0,
                    intrinsic_height: 0,
                    flags: 0
                )
            }
            return rune_svg_render(
                base,
                rawBuf.count,
                maxSide,
                dark,
                imageIORasterDecodeCallback,
                imageIORasterFreeCallback,
                nil
            )
        }

        guard let ptr = result.rgba_ptr,
              result.rgba_len > 0,
              result.width > 0,
              result.height > 0
        else {
            rune_svg_free_result(result)
            return nil
        }

        let width = Int(result.width)
        let height = Int(result.height)
        let expectedLen = width * height * 4
        guard result.rgba_len >= expectedLen else {
            rune_svg_free_result(result)
            return nil
        }

        let copied = Data(bytes: ptr, count: expectedLen)
        rune_svg_free_result(result)

        guard let provider = CGDataProvider(data: copied as CFData),
              let cgImage = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: displayP3Space,
                  bitmapInfo: CGBitmapInfo(
                      rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                          | CGBitmapInfo.byteOrder32Big.rawValue
                  ),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              )
        else {
            return nil
        }

        let isCrisp = (result.flags & UInt32(RUNE_SVG_FLAG_CRISP_EDGES)) != 0
        let isAdaptive = (result.flags & UInt32(RUNE_SVG_FLAG_THEME_ADAPTIVE)) != 0
        let intrinsic = CGSize(
            width: CGFloat(max(result.intrinsic_width, 1)),
            height: CGFloat(max(result.intrinsic_height, 1))
        )
        return Rendered(
            cgImage: cgImage,
            isCrispEdges: isCrisp,
            isThemeAdaptive: isAdaptive,
            intrinsicPixelSize: intrinsic
        )
    }
}

// MARK: - Embedded Raster ImageIO Callback (Display P3)

private let imageIORasterDecodeCallback: RuneSVGRasterDecodeFn = { _, bytesPtr, bytesLen, maxSide, outLength in
    guard let bytesPtr, bytesLen > 0, bytesLen <= 2 * 1024 * 1024, maxSide > 0 else {
        return nil
    }
    let cfData = CFDataCreateWithBytesNoCopy(nil, bytesPtr, bytesLen, kCFAllocatorNull)
    guard let cfData,
          let source = CGImageSourceCreateWithData(
              cfData,
              [kCGImageSourceShouldCache: false] as CFDictionary
          )
    else {
        return nil
    }
    guard let type = CGImageSourceGetType(source) as String?,
          [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.webP.identifier].contains(type)
    else { return nil }
    let count = CGImageSourceGetCount(source)
    guard count > 0 else { return nil }

    let maxSourceDim = 4096
    let bestIndex = 0
    guard let props = CGImageSourceCopyPropertiesAtIndex(source, bestIndex, nil) as? [CFString: Any],
          let bestW = props[kCGImagePropertyPixelWidth] as? Int,
          let bestH = props[kCGImagePropertyPixelHeight] as? Int,
          bestW > 0, bestH > 0, bestW <= maxSourceDim, bestH <= maxSourceDim
    else { return nil }
    let limit = min(Int(maxSide), 240)
    let cgImage: CGImage?
    if max(bestW, bestH) > limit {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        cgImage = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, opts as CFDictionary)
    } else {
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
        ]
        cgImage = CGImageSourceCreateImageAtIndex(source, bestIndex, opts as CFDictionary)
    }
    guard let decoded = cgImage else { return nil }

    let w = decoded.width
    let h = decoded.height
    guard w > 0, h > 0, w <= limit, h <= limit else { return nil }
    let (byteCount, overflow) = w.multipliedReportingOverflow(by: h * 4)
    guard !overflow, byteCount > 0, byteCount <= 16 * 1024 * 1024 else { return nil }

    guard let raw = calloc(1, byteCount)?.assumingMemoryBound(to: UInt8.self) else {
        return nil
    }
    defer { free(raw) }
    let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(
        data: raw,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: space,
        bitmapInfo: bitmapInfo
    ) else {
        return nil
    }
    ctx.interpolationQuality = .high
    ctx.draw(decoded, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let p3Image = ctx.makeImage() else { return nil }
    let encoded = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, p3Image, nil)
    guard CGImageDestinationFinalize(destination),
          let png = profilelessPNG(encoded as Data),
          let allocation = malloc(png.count)?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    png.copyBytes(to: allocation, count: png.count)
    outLength?.pointee = png.count
    return allocation
}

/// Keep only critical PNG chunks: pixels are already P3, so resvg must not transform them.
private func profilelessPNG(_ data: Data) -> Data? {
    let bytes = [UInt8](data)
    guard bytes.count >= 8 else { return nil }
    var output = Data(bytes.prefix(8))
    var offset = 8
    while offset + 12 <= bytes.count {
        let length = bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
        guard length <= bytes.count - offset - 12 else { return nil }
        let end = offset + length + 12
        if bytes[offset + 4] & 0x20 == 0 {
            output.append(contentsOf: bytes[offset..<end])
        }
        offset = end
    }
    return offset == bytes.count ? output : nil
}

private let imageIORasterFreeCallback: RuneSVGRasterFreeFn = { _, rgbaPtr, _ in
    if let rgbaPtr {
        free(rgbaPtr)
    }
}

// MARK: - Bounded 4 MiB-Stack POSIX Worker Pool

private final class SVGWorkerPool: @unchecked Sendable {
    private struct Job: Sendable {
        let data: Data
        let maxSide: UInt32
        let dark: Bool
        let finish: @Sendable (RuneSVGEngine.Rendered?) -> Void
    }
    private let queue = Mutex<[Job]>([])
    private let ready = DispatchSemaphore(value: 0)
    private var workerCount = 0

    init(workerCount: Int, stackSize: Int) {
        var attr = pthread_attr_t()
        pthread_attr_init(&attr)
        defer { pthread_attr_destroy(&attr) }
        guard pthread_attr_setstacksize(&attr, max(stackSize, Int(PTHREAD_STACK_MIN))) == 0 else { return }
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED)
        pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INITIATED, 0)
        for _ in 0..<max(workerCount, 1) {
            var thread: pthread_t?
            let ctx = Unmanaged.passRetained(self).toOpaque()
            if pthread_create(&thread, &attr, svgWorkerThreadEntry, ctx) == 0 {
                self.workerCount += 1
            } else {
                Unmanaged<SVGWorkerPool>.fromOpaque(ctx).release()
            }
        }
    }

    func submit(data: Data, maxSide: UInt32, dark: Bool,
                finish: @escaping @Sendable (RuneSVGEngine.Rendered?) -> Void) {
        guard workerCount > 0 else { finish(nil); return }
        let accepted = queue.withLock { jobs in
            guard jobs.count < 128 else { return false }
            jobs.append(Job(data: data, maxSide: maxSide, dark: dark, finish: finish))
            return true
        }
        if accepted { ready.signal() } else { finish(nil) }
    }

    func rasterize(data: Data, maxSide: UInt32, dark: Bool) -> RuneSVGEngine.Rendered? {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<RuneSVGEngine.Rendered?>(nil)
        submit(data: data, maxSide: maxSide, dark: dark) { rendered in
            result.withLock { $0 = rendered }
            done.signal()
        }
        done.wait()
        return result.withLock { $0 }
    }

    fileprivate func workerLoop() {
        pthread_setname_np("com.opencode.runesvg.worker")
        while true {
            ready.wait()
            let job = queue.withLock { $0.removeFirst() }
            let rendered = autoreleasepool {
                RuneSVGEngine.rasterizeOnWorker(data: job.data, maxSide: job.maxSide, dark: job.dark)
            }
            job.finish(rendered)
        }
    }
}

private let svgWorkerThreadEntry: @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? = { raw in
    let pool = Unmanaged<SVGWorkerPool>.fromOpaque(raw).takeUnretainedValue()
    pool.workerLoop()
    return nil
}
