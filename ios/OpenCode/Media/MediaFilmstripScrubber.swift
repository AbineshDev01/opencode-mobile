import SwiftUI
import UIKit

/// Visual metrics and pure geometry/scrubbing math for the fullscreen bottom
/// thumbnail filmstrip scrubber (`ExperimentalFeature.mediaCarousel`).
nonisolated enum MediaFilmstripMath {
  static let inactiveWidth: CGFloat = 28
  static let inactiveHeight: CGFloat = 40
  static let inactiveCornerRadius: CGFloat = 5
  static let inactiveOpacity: Double = 0.55
  static let inactiveSpacing: CGFloat = 3

  static let activeWidth: CGFloat = 42
  static let activeHeight: CGFloat = 46
  static let activeCornerRadius: CGFloat = 7
  static let activeBorderWidth: CGFloat = 1.75
  /// Extra breathing gap between the active thumbnail and each immediate neighbor.
  static let activeSideGap: CGFloat = 10
  /// Generous touch margin added to the leading/trailing ends of the rendered strip.
  static let hitMargin: CGFloat = 12

  /// Horizontal drag distance (pt) corresponding to one thumbnail step.
  static var scrubStep: CGFloat { inactiveWidth + inactiveSpacing }
  /// Total vertical height reserved for the filmstrip row.
  static var stripHeight: CGFloat { activeHeight + 8 }
  /// Thumbnail decode bound (px) for lightweight filmstrip previews.
  static let thumbnailMaxLongEdge: Int = 160

  /// Horizontal center offset of `index` relative to the viewport center when
  /// `selectedIndex` is centered at `0`.
  static func centerOffset(for index: Int, selectedIndex: Int) -> CGFloat {
    let delta = index - selectedIndex
    guard delta != 0 else { return 0 }
    let magnitude = abs(delta)
    let firstNeighborCenter = activeWidth / 2 + activeSideGap + inactiveWidth / 2
    let offset = firstNeighborCenter + CGFloat(magnitude - 1) * scrubStep
    return delta > 0 ? offset : -offset
  }

  /// Target page index and sub-step residual horizontal shift (pt) for a scrub
  /// drag starting at `startIndex` with horizontal translation `translationX`.
  /// Dragging left (`translationX < 0`) moves forward to higher indices,
  /// tracking the strip naturally under the finger.
  static func scrubPosition(
    startIndex: Int,
    translationX: CGFloat,
    count: Int,
    step: CGFloat = scrubStep
  ) -> (index: Int, residualOffset: CGFloat) {
    guard count > 0 else { return (0, 0) }
    let lastIndex = count - 1
    let clampedStart = min(max(startIndex, 0), lastIndex)
    guard count > 1, step.isFinite, step > 0, translationX.isFinite else {
      return (clampedStart, 0)
    }
    let rawContinuous = CGFloat(clampedStart) - translationX / step
    let lower: CGFloat = 0
    let upper = CGFloat(lastIndex)
    if rawContinuous < lower {
      let excessPoints = (lower - rawContinuous) * step
      return (0, MotionRubberBand(dimension: 28).stretch(excessPoints))
    }
    if rawContinuous > upper {
      let excessPoints = (rawContinuous - upper) * step
      return (lastIndex, -MotionRubberBand(dimension: 28).stretch(excessPoints))
    }
    let rounded = Int(rawContinuous.rounded())
    let targetIndex = min(max(rounded, 0), lastIndex)
    let residual = (CGFloat(targetIndex) - rawContinuous) * step
    return (targetIndex, residual)
  }

  /// Maps a tap's horizontal offset from the viewport center to the thumbnail
  /// index hit, or `nil` when tapping empty space outside the strip.
  static func indexAt(
    offsetFromCenter: CGFloat,
    selectedIndex: Int,
    count: Int
  ) -> Int? {
    guard count > 0, offsetFromCenter.isFinite else { return nil }
    let clampedSelected = min(max(selectedIndex, 0), count - 1)
    let activeHalf = activeWidth / 2 + activeSideGap / 2
    if abs(offsetFromCenter) <= activeHalf {
      return clampedSelected
    }
    let direction = offsetFromCenter > 0 ? 1 : -1
    let firstNeighborStart = activeWidth / 2 + activeSideGap
    let distancePastActive = abs(offsetFromCenter) - firstNeighborStart
    // Tapping in the breathing gap snaps to the nearest neighbor when past halfway.
    let stepOffset = max(0, distancePastActive)
    let neighborRank = Int(floor(stepOffset / scrubStep)) + 1
    let candidate = clampedSelected + direction * neighborRank
    guard (0..<count).contains(candidate) else { return nil }
    // Ensure the tap landed within or right beside the last visible thumbnail, not far in empty margin.
    let itemCenter = centerOffset(for: candidate, selectedIndex: clampedSelected)
    guard abs(offsetFromCenter - itemCenter) <= inactiveWidth / 2 + inactiveSpacing + 4 else {
      return nil
    }
    return candidate
  }

  /// Horizontal interactive bounds (`[minX, maxX]`, in viewport coordinates)
  /// covering only the rendered thumbnails plus a small touch margin so empty
  /// space beside short filmstrips passes taps and dismiss/zoom drags through.
  static func interactiveHorizontalBounds(
    selectedIndex: Int,
    count: Int,
    viewportWidth: CGFloat,
    residualOffset: CGFloat = 0,
    margin: CGFloat = hitMargin
  ) -> ClosedRange<CGFloat>? {
    guard count > 0, viewportWidth.isFinite, viewportWidth > 0 else { return nil }
    let clampedSelected = min(max(selectedIndex, 0), count - 1)
    let centerX = viewportWidth / 2 + residualOffset
    let firstHalf = clampedSelected == 0 ? activeWidth / 2 : inactiveWidth / 2
    let lastHalf = clampedSelected == count - 1 ? activeWidth / 2 : inactiveWidth / 2
    let leadingEdge = centerX + centerOffset(for: 0, selectedIndex: clampedSelected) - firstHalf - margin
    let trailingEdge = centerX + centerOffset(for: count - 1, selectedIndex: clampedSelected) + lastHalf + margin
    let minX = min(max(0, leadingEdge), viewportWidth)
    let maxX = min(max(minX, trailingEdge), viewportWidth)
    return minX...maxX
  }

  /// Bounded range of thumbnail indices visible inside `viewportWidth` (with
  /// offscreen buffer so entering/exiting items animate smoothly).
  static func visibleIndices(
    selectedIndex: Int,
    count: Int,
    viewportWidth: CGFloat
  ) -> Range<Int> {
    guard count > 0 else { return 0..<0 }
    let clampedSelected = min(max(selectedIndex, 0), count - 1)
    let halfWidth = max(viewportWidth, 320) / 2 + 96
    let maxSteps = Int(ceil(halfWidth / scrubStep)) + 2
    let lower = max(0, clampedSelected - maxSteps)
    let upper = min(count, clampedSelected + maxSteps + 1)
    return lower..<upper
  }
}

/// Stateful scrub tracker that deduplicates page boundary crossings so each
/// crossed boundary emits at most one selection haptic.
nonisolated struct MediaFilmstripScrubTracker: Equatable, Sendable {
  struct Update: Equatable, Sendable {
    var index: Int
    var didCrossBoundary: Bool
    var residualOffset: CGFloat
  }

  private(set) var isActive = false
  private(set) var startIndex = 0
  private(set) var currentIndex = 0

  mutating func begin(at index: Int, count: Int) {
    let clamped = count > 0 ? min(max(index, 0), count - 1) : 0
    isActive = true
    startIndex = clamped
    currentIndex = clamped
  }

  mutating func update(translationX: CGFloat, count: Int, step: CGFloat = MediaFilmstripMath.scrubStep) -> Update {
    guard isActive else {
      let clamped = count > 0 ? min(max(currentIndex, 0), count - 1) : 0
      return Update(index: clamped, didCrossBoundary: false, residualOffset: 0)
    }
    let position = MediaFilmstripMath.scrubPosition(
      startIndex: startIndex,
      translationX: translationX,
      count: count,
      step: step
    )
    let crossed = position.index != currentIndex
    currentIndex = position.index
    return Update(index: position.index, didCrossBoundary: crossed, residualOffset: position.residualOffset)
  }

  mutating func end() {
    isActive = false
  }
}

/// Centered interactive bottom thumbnail filmstrip scrubber for `FullscreenViewer`.
// tap-target: ok continuous 54 pt-tall horizontal scrub bar (Apple Photos-style); 28–42 pt thumbnails are scrub stops, not isolated buttons
struct MediaFilmstripScrubber: View {
  let pages: [TranscriptImagePreview.Page]
  let selectedID: String
  var server: OpenCodeServer? = nil
  let onScrubBegan: () -> Void
  let onScrubSelect: (String) -> Void
  let onTapSelect: (String) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @State private var tracker = MediaFilmstripScrubTracker()
  @State private var residualOffset: CGFloat = 0

  private struct VisiblePage {
    let index: Int
    let page: TranscriptImagePreview.Page
  }

  private var selectedIndex: Int {
    pages.firstIndex(where: { $0.id == selectedID }) ?? 0
  }

  var body: some View {
    let activeIndex = selectedIndex
    let pageCount = pages.count
    let isScrubbing = tracker.isActive
    GeometryReader { proxy in
      let centerX = proxy.size.width / 2
      let centerY = proxy.size.height / 2
      let visible = MediaFilmstripMath.visibleIndices(
        selectedIndex: activeIndex,
        count: pageCount,
        viewportWidth: proxy.size.width
      )
      let visiblePages = visible.map { VisiblePage(index: $0, page: pages[$0]) }
      let hitBounds = MediaFilmstripMath.interactiveHorizontalBounds(
        selectedIndex: activeIndex,
        count: pageCount,
        viewportWidth: proxy.size.width,
        residualOffset: residualOffset
      )

      ZStack {
        ForEach(visiblePages, id: \.page.id) { entry in
          let isSelected = entry.index == activeIndex
          let offset = MediaFilmstripMath.centerOffset(for: entry.index, selectedIndex: activeIndex)
          let width = isSelected ? MediaFilmstripMath.activeWidth : MediaFilmstripMath.inactiveWidth
          let height = isSelected ? MediaFilmstripMath.activeHeight : MediaFilmstripMath.inactiveHeight
          let radius = isSelected ? MediaFilmstripMath.activeCornerRadius : MediaFilmstripMath.inactiveCornerRadius

          MediaFilmstripThumbnailCell(
            page: entry.page,
            server: server,
            isSelected: isSelected,
            isScrubbing: isScrubbing,
            width: width,
            height: height,
            cornerRadius: radius,
            colorScheme: colorScheme
          )
          .opacity(isSelected ? 1 : MediaFilmstripMath.inactiveOpacity)
          .shadow(color: isSelected ? Color.black.opacity(0.35) : .clear, radius: 4, x: 0, y: 1)
          .position(x: centerX + offset + residualOffset, y: centerY)
          .zIndex(isSelected ? 1 : 0)
        }
      }
      .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: activeIndex)
      .animation(isScrubbing ? nil : Motion.layout.animation(reduceMotion: reduceMotion), value: residualOffset)
      .overlay {
        MediaFilmstripTouchOverlay(
          isInteractive: pageCount >= 2,
          hitBounds: hitBounds,
          onBegin: {
            tracker.begin(at: selectedIndex, count: pages.count)
            residualOffset = 0
            onScrubBegan()
          },
          onChange: { translationX in
            let update = tracker.update(translationX: translationX, count: pages.count)
            residualOffset = update.residualOffset
            if update.didCrossBoundary, pages.indices.contains(update.index) {
              onScrubSelect(pages[update.index].id)
            }
          },
          onEnd: {
            tracker.end()
            withAnimation(Motion.layout.animation(reduceMotion: reduceMotion)) {
              residualOffset = 0
            }
          },
          onTap: { offsetFromCenter in
            guard let tappedIndex = MediaFilmstripMath.indexAt(
              offsetFromCenter: offsetFromCenter,
              selectedIndex: selectedIndex,
              count: pages.count
            ), pages.indices.contains(tappedIndex), tappedIndex != selectedIndex else { return }
            onTapSelect(pages[tappedIndex].id)
          }
        )
      }
    }
    .frame(height: MediaFilmstripMath.stripHeight)
    .onChange(of: pageCount < 2) { _, disabled in
      if disabled {
        tracker.end()
        residualOffset = 0
      }
    }
    .onDisappear {
      tracker.end()
      residualOffset = 0
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Media filmstrip")
    .accessibilityValue(Self.accessibilityValue(pages: pages, selectedIndex: activeIndex))
    .accessibilityAdjustableAction { direction in
      switch direction {
      case .increment:
        let next = min(activeIndex + 1, pageCount - 1)
        if next != activeIndex, pages.indices.contains(next) {
          onTapSelect(pages[next].id)
        }
      case .decrement:
        let prev = max(activeIndex - 1, 0)
        if prev != activeIndex, pages.indices.contains(prev) {
          onTapSelect(pages[prev].id)
        }
      @unknown default:
        break
      }
    }
    .accessibilityIdentifier("image-gallery-filmstrip")
  }

  static func accessibilityValue(pages: [TranscriptImagePreview.Page], selectedIndex: Int) -> String {
    let count = pages.count
    guard pages.indices.contains(selectedIndex) else {
      return "Item \(min(selectedIndex + 1, max(count, 1))) of \(count)"
    }
    let page = pages[selectedIndex]
    if let title = page.displayTitle {
      return "\(title), \(selectedIndex + 1) of \(count)"
    }
    let noun = switch page.kind {
    case .video: "Video"
    case .image: "Image"
    default: "Item"
    }
    return "\(noun) \(selectedIndex + 1) of \(count)"
  }
}

/// Memory-only thumbnail lookup for filmstrip pages (never touches disk on the main thread).
/// Prefers compact thumbnails over full-resolution images to avoid sampling multi-megapixel
/// textures inside 28–42 pt filmstrip cells.
private enum MediaFilmstripThumbnailLookup {
  static func cached(for page: TranscriptImagePreview.Page, server: OpenCodeServer?) -> UIImage? {
    if let small = MediaReferenceResolver.cachedThumbnail(
      id: page.id,
      mediaHash: page.mediaHash,
      maxLongEdge: MediaFilmstripMath.thumbnailMaxLongEdge
    ) {
      return small
    }
    if let mosaic = MediaReferenceResolver.cachedThumbnail(
      id: page.id,
      mediaHash: page.mediaHash,
      maxLongEdge: ImageDownsampling.mosaicThumbnailLongEdge
    ) {
      return mosaic
    }
    if let carousel = MediaReferenceResolver.cachedThumbnail(
      id: page.id,
      mediaHash: page.mediaHash,
      maxLongEdge: MediaCarouselLayout.cardThumbnailLongEdge
    ) {
      return carousel
    }
    if let standard = MediaReferenceResolver.cachedThumbnail(
      id: page.id,
      mediaHash: page.mediaHash,
      maxLongEdge: ImageDownsampling.thumbnailLongEdge
    ) {
      return standard
    }
    if let file = page.file, let server {
      if let cached = SessionMediaTileLoader.cached(file.reference, server: server, directory: file.directory)?.image {
        return cached
      }
      if let target = file.target,
         let preview = AgentImagePreviews.shared.image(.init(server: server.persistenceID, path: target.absolutePath)) {
        return preview
      }
    }
    return nil
  }
}

/// Renders one filmstrip thumbnail preferring compact memory-cached thumbnails
/// before falling back to `page.image`, with bounded off-main-actor thumbnail
/// decoding only while the scrubber is idle (`!isScrubbing`).
private struct MediaFilmstripThumbnailCell: View {
  let page: TranscriptImagePreview.Page
  let server: OpenCodeServer?
  let isSelected: Bool
  let isScrubbing: Bool
  let width: CGFloat
  let height: CGFloat
  let cornerRadius: CGFloat
  let colorScheme: ColorScheme

  @State private var decodedThumbnail: UIImage?

  private var cachedCompactThumbnail: UIImage? {
    decodedThumbnail ?? MediaFilmstripThumbnailLookup.cached(for: page, server: server)
  }

  private var resolvedImage: UIImage? {
    cachedCompactThumbnail ?? page.image
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let placeholderFill = colorScheme == .dark ? Color.white.opacity(0.14) : Color.primary.opacity(0.12)
    let activeBorder = colorScheme == .dark ? Color.white : Color.primary
    let inactiveBorder = colorScheme == .dark ? Color.white.opacity(0.16) : Color.primary.opacity(0.14)

    ZStack {
      placeholderFill
      if let image = resolvedImage {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
          .frame(width: width, height: height)
          .clipped()
      } else if page.isVideo {
        Image(systemName: "play.fill")
          .font(.caption2)
          .foregroundStyle(.white.opacity(0.75))
      } else if page.isUnavailable || page.loadFailed {
        Image(systemName: "photo")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: width, height: height)
    .clipShape(shape)
    .overlay {
      shape.strokeBorder(
        isSelected ? activeBorder : inactiveBorder,
        lineWidth: isSelected ? MediaFilmstripMath.activeBorderWidth : 0.5
      )
    }
    .task(id: "\(page.id)|\(isScrubbing)|\(cachedCompactThumbnail != nil)") {
      // Never start network downloads or background decodes while scrubbing rapidly.
      guard cachedCompactThumbnail == nil, !isScrubbing else { return }
      if let file = page.file, let server, page.image == nil, file.reference.kind == .image,
         SessionMediaTileLoader.reads(file.reference, directory: file.directory) {
        if let loaded = await SessionMediaTileLoader.load(file.reference, server: server, directory: file.directory)?.image,
           !Task.isCancelled {
          decodedThumbnail = loaded
        }
        return
      }
      let bytes: Data? = if let original = page.original, !original.isEmpty {
        original
      } else if let hash = page.mediaHash {
        MediaReferenceResolver.cachedData(hash)
      } else {
        nil
      }
      guard let bytes, !bytes.isEmpty else { return }
      let thumbnail = await MediaReferenceResolver.decodeThumbnail(
        id: page.id,
        data: bytes,
        mediaHash: page.mediaHash,
        maxLongEdge: MediaFilmstripMath.thumbnailMaxLongEdge
      )
      guard !Task.isCancelled, let thumbnail else { return }
      decodedThumbnail = thumbnail
    }
  }
}

/// UIKit gesture host for the bottom filmstrip scrubber:
/// - Restricts hit-testing via `point(inside:with:)` to the rendered thumbnail
///   extent so empty margins beside short strips pass taps and dismiss/zoom
///   gestures through to the viewer.
/// - Excluded from `MediaViewerController.dismissPan` via `gestureRecognizer(_:shouldReceive:)`
///   in `MediaPresentation.swift`.
/// - Owns horizontal pan (scrubbing) and tap (direct jump) recognizers on the
///   overlay above `TabView`.
private struct MediaFilmstripTouchOverlay: UIViewRepresentable {
  let isInteractive: Bool
  let hitBounds: ClosedRange<CGFloat>?
  let onBegin: () -> Void
  let onChange: (CGFloat) -> Void
  let onEnd: () -> Void
  let onTap: (CGFloat) -> Void

  func makeUIView(context: Context) -> MediaFilmstripTouchView {
    let view = MediaFilmstripTouchView()
    apply(to: view)
    return view
  }

  func updateUIView(_ view: MediaFilmstripTouchView, context: Context) {
    apply(to: view)
  }

  private func apply(to view: MediaFilmstripTouchView) {
    view.onBegin = onBegin
    view.onChange = onChange
    view.onEnd = onEnd
    view.onTap = onTap
    view.hitBounds = hitBounds
    view.isInteractive = isInteractive
  }
}

final class MediaFilmstripTouchView: UIView, UIGestureRecognizerDelegate {
  var onBegin: () -> Void = {}
  var onChange: (CGFloat) -> Void = { _ in }
  var onEnd: () -> Void = {}
  var onTap: (CGFloat) -> Void = { _ in }
  var hitBounds: ClosedRange<CGFloat>?

  var isInteractive = false {
    didSet {
      guard isInteractive != oldValue else { return }
      isUserInteractionEnabled = isInteractive
      panRecognizer.isEnabled = isInteractive
      tapRecognizer.isEnabled = isInteractive
      // Never call SwiftUI state-mutating callbacks synchronously inside updateUIView.
      if !isInteractive { isTrackingPan = false }
    }
  }

  private lazy var panRecognizer: UIPanGestureRecognizer = {
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    pan.maximumNumberOfTouches = 1
    pan.cancelsTouchesInView = true
    pan.delegate = self
    return pan
  }()

  private lazy var tapRecognizer: UITapGestureRecognizer = {
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    tap.cancelsTouchesInView = true
    tap.delegate = self
    return tap
  }()

  private var isTrackingPan = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    accessibilityElementsHidden = true
    panRecognizer.isEnabled = false
    tapRecognizer.isEnabled = false
    tapRecognizer.require(toFail: panRecognizer)
    addGestureRecognizer(panRecognizer)
    addGestureRecognizer(tapRecognizer)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // Explicit and nonisolated (swiftlang/swift#88036).
  nonisolated deinit {}

  override func willMove(toWindow newWindow: UIWindow?) {
    super.willMove(toWindow: newWindow)
    // Detachment resets tracking locally; SwiftUI .onDisappear owns state reset.
    if newWindow == nil { isTrackingPan = false }
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard isInteractive, bounds.contains(point) else { return false }
    guard let hitBounds else { return false }
    return hitBounds.contains(point.x)
  }

  @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
    switch recognizer.state {
    case .began:
      isTrackingPan = true
      onBegin()
      onChange(recognizer.translation(in: self).x)
    case .changed:
      guard isTrackingPan else { return }
      onChange(recognizer.translation(in: self).x)
    case .ended, .cancelled, .failed:
      guard isTrackingPan else { return }
      isTrackingPan = false
      onEnd()
    case .possible:
      break
    @unknown default:
      if isTrackingPan {
        isTrackingPan = false
        onEnd()
      }
    }
  }

  @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
    guard recognizer.state == .ended, isInteractive, bounds.width > 0 else { return }
    let offsetFromCenter = recognizer.location(in: self).x - bounds.midX
    onTap(offsetFromCenter)
  }

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard isInteractive, bounds.width > 0 else { return false }
    if gestureRecognizer === panRecognizer {
      let velocity = panRecognizer.velocity(in: self)
      return abs(velocity.x) >= abs(velocity.y)
    }
    return true
  }
}