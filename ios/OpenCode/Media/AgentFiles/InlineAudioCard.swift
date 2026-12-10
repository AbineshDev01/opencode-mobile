import SwiftUI
import UIKit

// MARK: - Inline audio card (Option B1 — Refined Hairline)

/// Full-width inline audio player rendered under assistant paragraphs for `.audio` files.
/// Pure SwiftUI leaf: receives `Equatable` values, a plain `@Observable` controller from
/// the environment, and an `onOpen` closure (no TCA stores or `@Dependency` in cells).
struct InlineAudioCard: View {
  let file: AgentFileReference
  let server: OpenCodeServer
  let directory: String?
  let controller: InlineAudioPlayerController
  let onOpen: (AgentFileReference) -> Void

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var isDragging = false
  @State private var scrubFraction: Double?

  private var key: InlineAudioPlayerController.Key {
    InlineAudioPlayerController.Key(file: file, server: server, directory: directory)
  }

  private var cachedTileDuration: TimeInterval? {
    SessionMediaTileLoader.cached(file, server: server, directory: directory)?.duration
  }

  private var cornerRadius: CGFloat {
    TranscriptMetrics.cardCornerRadius
  }

  private var surfaceFill: Color {
    colorScheme == .dark ? Color(white: 0.105) : Color(.secondarySystemBackground)
  }

  private var borderGradient: LinearGradient {
    let colors: [Color]
    if contrast == .increased {
      colors = colorScheme == .dark
        ? [Color.white.opacity(0.28), Color.white.opacity(0.16)]
        : [Color.black.opacity(0.22), Color.black.opacity(0.28)]
    } else {
      colors = colorScheme == .dark
        ? [Color.white.opacity(0.10), Color.white.opacity(0.045)]
        : [Color.black.opacity(0.05), Color.black.opacity(0.08)]
    }
    return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
  }

  var body: some View {
    let state = controller.snapshot(for: key, durationFallback: cachedTileDuration)
    let displayedFraction = scrubFraction ?? state.progress
    let display = InlineAudioPlayerController.timeDisplay(
      fileName: file.name,
      state: state,
      scrubFraction: scrubFraction
    )
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let canScrub = (state.duration ?? 0) > 0

    HStack(alignment: .center, spacing: 8) {
      playPauseButton(state: state)
      VStack(alignment: .leading, spacing: 0) {
        topRow(state: state, display: display)
        InlineAudioScrubber(
          fraction: displayedFraction,
          isInteractive: canScrub,
          isActive: state.isActive || scrubFraction != nil,
          isDragging: $isDragging,
          colorScheme: colorScheme,
          contrast: contrast,
          reduceMotion: reduceMotion,
          accessibilityValue: scrubberAccessibilityValue(state: state, fraction: displayedFraction),
          onBegin: { fraction in
            isDragging = true
            controller.beginScrub(for: key)
            scrubFraction = fraction
          },
          onChanged: { fraction in
            scrubFraction = fraction
          },
          onEnded: { fraction in
            isDragging = false
            scrubFraction = nil
            controller.seek(toFraction: fraction, for: key, durationHint: state.duration)
          },
          onCancel: {
            isDragging = false
            scrubFraction = nil
            controller.cancelScrub(for: key)
          },
          onTap: { fraction in
            controller.seek(toFraction: fraction, for: key, durationHint: state.duration)
          },
          onAdjust: { direction in
            controller.stepAccessibility(direction: direction, for: key, durationHint: state.duration)
          }
        )
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.leading, 8)
    .padding(.trailing, 14)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(surfaceFill, in: shape)
    .overlay {
      shape.strokeBorder(borderGradient, lineWidth: 0.5)
        .allowsHitTesting(false)
    }
    .contentShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    .contentShape(.contextMenuPreview, shape)
    .mediaZoomSource(id: file.zoomSourceID, cornerRadius: cornerRadius)
    .transcriptDragSource(
      .agentFile(file: file, server: server, directory: directory),
      cornerRadius: cornerRadius
    )
    .contextMenu {
      Button(
        state.isPlaying ? "Pause" : "Play",
        systemImage: state.isPlaying ? "pause.fill" : "play.fill"
      ) {
        togglePlayback()
      }
      Button("Open Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") {
        openFullscreen()
      }
    }
    .onChange(of: key) { oldKey, _ in
      if scrubFraction != nil || isDragging {
        controller.cancelScrub(for: oldKey)
        scrubFraction = nil
        isDragging = false
      }
    }
    .accessibilityIdentifier("inline-audio-card")
  }

  private func buttonFill(isPlaying: Bool) -> Color {
    if colorScheme == .dark {
      let rest = contrast == .increased ? 0.16 : 0.09
      let active = contrast == .increased ? 0.24 : 0.16
      return Color.white.opacity(isPlaying ? active : rest)
    } else {
      let rest = contrast == .increased ? 0.13 : 0.06
      let active = contrast == .increased ? 0.20 : 0.11
      return Color.black.opacity(isPlaying ? active : rest)
    }
  }

  private func playPauseButton(state: InlineAudioPlayerController.ClipState) -> some View {
    Button(action: togglePlayback) {
      ZStack {
        Circle()
          .fill(buttonFill(isPlaying: state.isPlaying))
          .frame(width: 36, height: 36)
          .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: state.isPlaying)
        if state.isLoading {
          ProgressView()
            .controlSize(.small)
            .accessibilityHidden(true)
        } else {
          Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.primary)
            .offset(x: state.isPlaying ? 0 : 1)
            .accessibilityHidden(true)
        }
      }
      .openCodeTapTarget(minSize: 44)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(playButtonAccessibilityLabel(state: state))
    .accessibilityValue(playButtonAccessibilityValue(state: state))
    .accessibilityIdentifier("inline-audio-play-button")
  }

  private func topRow(
    state: InlineAudioPlayerController.ClipState,
    display: InlineAudioPlayerController.TimeDisplay
  ) -> some View {
    Button(action: openFullscreen) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(file.name)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 0)
        timeLabel(display)
      }
      .padding(.vertical, 2)
      .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Open \(file.name)")
    .accessibilityValue(topRowAccessibilityValue(state: state, display: display))
    .accessibilityHint("Opens fullscreen audio player")
    .accessibilityIdentifier("inline-audio-open-button")
  }

  @ViewBuilder
  private func timeLabel(_ display: InlineAudioPlayerController.TimeDisplay) -> some View {
    switch display {
    case let .resting(text):
      Text(text)
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    case let .active(elapsed, total):
      HStack(spacing: 0) {
        Text(elapsed)
          .foregroundStyle(.primary)
        if let total {
          Text(" / \(total)")
            .foregroundStyle(.secondary)
        }
      }
      .font(.caption.monospacedDigit())
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
    case let .failed(message):
      Text(message)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  private func togglePlayback() {
    controller.togglePlayPause(file: file, server: server, directory: directory)
  }

  private func openFullscreen() {
    controller.pause()
    onOpen(file)
  }

  private func playButtonAccessibilityLabel(state: InlineAudioPlayerController.ClipState) -> String {
    switch state.phase {
    case .playing: "Pause \(file.name)"
    case .loading: "Loading \(file.name)"
    case .idle, .paused, .failed: "Play \(file.name)"
    }
  }

  private func playButtonAccessibilityValue(state: InlineAudioPlayerController.ClipState) -> String {
    switch state.phase {
    case .failed:
      return InlineAudioPlayerController.errorMessage
    case .loading:
      return "Loading"
    case .playing, .paused:
      let elapsed = ClockText.duration(state.elapsed)
      if let duration = state.duration, duration > 0 {
        return "\(state.isPlaying ? "Playing" : "Paused"), \(elapsed) of \(ClockText.duration(duration))"
      }
      return "\(state.isPlaying ? "Playing" : "Paused"), \(elapsed)"
    case .idle:
      let format = InlineAudioPlayerController.formatLabel(for: file.name)
      if let duration = state.duration, duration > 0 {
        return "\(format), \(ClockText.duration(duration))"
      }
      return format
    }
  }

  private func topRowAccessibilityValue(
    state: InlineAudioPlayerController.ClipState,
    display: InlineAudioPlayerController.TimeDisplay
  ) -> String {
    switch display {
    case let .resting(text): return text
    case let .failed(message): return message
    case let .active(elapsed, total):
      if let total { return "\(elapsed) of \(total)" }
      return state.isPlaying ? "Playing, \(elapsed)" : elapsed
    }
  }

  private func scrubberAccessibilityValue(
    state: InlineAudioPlayerController.ClipState,
    fraction: Double
  ) -> String {
    guard let duration = state.duration, duration > 0 else {
      return state.isFailed ? InlineAudioPlayerController.errorMessage : "Not loaded"
    }
    let current = InlineAudioPlayerController.targetTime(forFraction: fraction, duration: duration)
    return "\(ClockText.duration(current)) of \(ClockText.duration(duration))"
  }
}

/// Apple Music–style fluid rounded capsule scrubber (`3.5 pt` rest, `6.5 pt` dragging, no bead thumb).
private struct InlineAudioScrubber: View {
  let fraction: Double
  let isInteractive: Bool
  let isActive: Bool
  @Binding var isDragging: Bool
  let colorScheme: ColorScheme
  let contrast: ColorSchemeContrast
  let reduceMotion: Bool
  let accessibilityValue: String
  let onBegin: (Double) -> Void
  let onChanged: (Double) -> Void
  let onEnded: (Double) -> Void
  let onCancel: () -> Void
  let onTap: (Double) -> Void
  let onAdjust: (AccessibilityAdjustmentDirection) -> Void

  private var barHeight: CGFloat { isDragging ? 6.5 : 3.5 }

  private var trackColor: Color {
    if colorScheme == .dark {
      let rest = contrast == .increased ? 0.20 : 0.11
      let active = contrast == .increased ? 0.28 : 0.16
      return Color.white.opacity(isDragging ? active : rest)
    } else {
      let rest = contrast == .increased ? 0.16 : 0.09
      let active = contrast == .increased ? 0.24 : 0.14
      return Color.black.opacity(isDragging ? active : rest)
    }
  }

  private var fillColor: Color {
    if colorScheme == .dark {
      let rest = contrast == .increased ? 0.92 : 0.78
      return Color.white.opacity(isDragging ? 0.96 : rest)
    } else {
      let rest = contrast == .increased ? 0.88 : 0.70
      return Color.black.opacity(isDragging ? 0.92 : rest)
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let width = max(proxy.size.width, 0)
      let clamped = InlineAudioPlayerController.clampedFraction(fraction)
      let fillWidth = isActive ? width * clamped : 0

      ZStack(alignment: .leading) {
        Capsule()
          .fill(trackColor)
          .frame(height: barHeight)
        if fillWidth > 0 {
          Capsule()
            .fill(fillColor)
            .frame(width: fillWidth, height: barHeight)
        }
      }
      .frame(width: width, height: barHeight, alignment: .leading)
      .clipShape(Capsule())
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .overlay {
        InlineAudioScrubberTouchOverlay(
          isInteractive: isInteractive,
          onBegin: onBegin,
          onChange: onChanged,
          onEnd: onEnded,
          onCancel: onCancel,
          onTap: onTap
        )
      }
    }
    .frame(height: 22)
    .animation(Motion.press.animation(isDragging ? .enter : .exit, reduceMotion: reduceMotion), value: isDragging)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Audio position")
    .accessibilityValue(accessibilityValue)
    .audioScrubberAdjustable(enabled: isInteractive, action: onAdjust)
    .accessibilityIdentifier("inline-audio-scrubber")
  }
}

private extension View {
  @ViewBuilder
  func audioScrubberAdjustable(
    enabled: Bool,
    action: @escaping (AccessibilityAdjustmentDirection) -> Void
  ) -> some View {
    if enabled {
      accessibilityAdjustableAction(action)
    } else {
      self
    }
  }
}

/// UIKit gesture overlay for `InlineAudioScrubber`:
/// - Registers its bounds in an embedded `DrawerPanExclusionSpace` while interactive so
///   neither the session drawer (`DirectionalPanGestureRecognizer`) nor full-width back-swipe
///   steals horizontal scrubber drags.
/// - Uses a horizontal-only `UIPanGestureRecognizer` (`abs(velocity.x) > abs(velocity.y)`)
///   so vertical drags fall through cleanly to `UICollectionView` scrolling.
/// - Handles `.cancelled`, `.failed`, and window detachment deterministically so scrub state
///   never sticks.
/// - Uses a `UITapGestureRecognizer` (requiring pan to fail) for direct tap-to-seek.
private struct InlineAudioScrubberTouchOverlay: UIViewRepresentable {
  let isInteractive: Bool
  let onBegin: (Double) -> Void
  let onChange: (Double) -> Void
  let onEnd: (Double) -> Void
  let onCancel: () -> Void
  let onTap: (Double) -> Void

  func makeUIView(context: Context) -> ScrubberTouchView {
    let view = ScrubberTouchView()
    apply(to: view)
    return view
  }

  func updateUIView(_ view: ScrubberTouchView, context: Context) {
    apply(to: view)
  }

  private func apply(to view: ScrubberTouchView) {
    view.onBegin = onBegin
    view.onChange = onChange
    view.onEnd = onEnd
    view.onCancel = onCancel
    view.onTap = onTap
    view.isInteractive = isInteractive
  }

  final class ScrubberTouchView: UIView, UIGestureRecognizerDelegate {
    var onBegin: (Double) -> Void = { _ in }
    var onChange: (Double) -> Void = { _ in }
    var onEnd: (Double) -> Void = { _ in }
    var onCancel: () -> Void = {}
    var onTap: (Double) -> Void = { _ in }

    var isInteractive = false {
      didSet {
        guard isInteractive != oldValue else { return }
        isUserInteractionEnabled = isInteractive
        panRecognizer.isEnabled = isInteractive
        tapRecognizer.isEnabled = isInteractive
        if !isInteractive, isTrackingPan {
          isTrackingPan = false
          onCancel()
        }
        updateExclusionFrame()
      }
    }

    private let exclusionSpace = DrawerPanExclusionSpace()
    private let exclusionID = UUID()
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
      addSubview(exclusionSpace)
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

    override func layoutSubviews() {
      super.layoutSubviews()
      exclusionSpace.frame = bounds
      updateExclusionFrame()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil {
        exclusionSpace.frames.removeAll()
        if isTrackingPan {
          isTrackingPan = false
          onCancel()
        }
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil {
        updateExclusionFrame()
      }
    }

    private var isVisibleInHierarchy: Bool {
      var current: UIView? = self
      while let view = current {
        if view.isHidden || view.alpha <= 0.001 { return false }
        current = view.superview
      }
      return true
    }

    private func updateExclusionFrame() {
      if isInteractive, window != nil, !bounds.isEmpty, isVisibleInHierarchy {
        exclusionSpace.frames[exclusionID] = bounds
      } else {
        exclusionSpace.frames.removeValue(forKey: exclusionID)
      }
    }

    private func fraction(for recognizer: UIGestureRecognizer) -> Double {
      guard bounds.width > 0 else { return 0 }
      return InlineAudioPlayerController.clampedFraction(Double(recognizer.location(in: self).x / bounds.width))
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
      switch recognizer.state {
      case .began:
        isTrackingPan = true
        onBegin(fraction(for: recognizer))
      case .changed:
        guard isTrackingPan else { return }
        onChange(fraction(for: recognizer))
      case .ended:
        guard isTrackingPan else { return }
        isTrackingPan = false
        onEnd(fraction(for: recognizer))
      case .cancelled, .failed:
        guard isTrackingPan else { return }
        isTrackingPan = false
        onCancel()
      case .possible:
        break
      @unknown default:
        if isTrackingPan {
          isTrackingPan = false
          onCancel()
        }
      }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
      guard recognizer.state == .ended, isInteractive, bounds.width > 0 else { return }
      onTap(fraction(for: recognizer))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard isInteractive, bounds.width > 0 else { return false }
      if gestureRecognizer === panRecognizer {
        let velocity = panRecognizer.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
      }
      return true
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      gestureRecognizer === panRecognizer
        && otherGestureRecognizer is UIPanGestureRecognizer
        && otherGestureRecognizer.view is UIScrollView
    }
  }
}