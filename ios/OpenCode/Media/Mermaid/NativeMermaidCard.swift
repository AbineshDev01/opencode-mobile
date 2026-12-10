import Dependencies
import RuneMermaidKit
import SwiftUI
import Synchronization

/// Helper actions for Mermaid cards kept outside `View` structs so views stay
/// free of `@Dependency` property wrappers (`correct-check.py` `view-dependency`).
@MainActor
enum MermaidSourceActions {
  static func copy(_ source: String) {
    @Dependency(\.haptics) var haptics
    @Dependency(\.pasteboard) var pasteboard
    haptics.play(.tap)
    Task { await pasteboard.setString(source) }
  }

  static func isZoomHidden(_ mediaID: String) -> Bool {
    MediaZoomSources.shared.isHidden([mediaID])
  }
}

/// Plain `@MainActor` animator driving 60–120 Hz semantic piece transitions
/// during live Mermaid streaming and settle, with zero TCA actions and 0% idle
/// CPU once every piece settles.
@MainActor
final class NativeMermaidAnimator {
  nonisolated static let glideSeconds: TimeInterval = 0.26
  nonisolated static let nodeEnterSeconds: TimeInterval = 0.24
  nonisolated static let edgeDrawSeconds: TimeInterval = 0.28
  nonisolated static let edgeLabelDelaySeconds: TimeInterval = 0.10
  nonisolated static let frameEnterSeconds: TimeInterval = 0.24
  nonisolated static let nodeInitialScale: CGFloat = 0.95

  struct PieceSnapshot: Sendable {
    let key: String
    let kind: RuneMermaidPieceKind
    let origin: CGPoint
  }

  private struct PieceTrack {
    var enter: (kind: RuneMermaidPieceKind, start: TimeInterval)?
    var glide: (from: CGSize, start: TimeInterval)?

    var endTime: TimeInterval {
      let enterEnd: TimeInterval = enter.map {
        $0.start + NativeMermaidAnimator.enterDuration(for: $0.kind)
      } ?? 0
      let glideEnd: TimeInterval = glide.map {
        $0.start + NativeMermaidAnimator.glideSeconds
      } ?? 0
      return max(enterEnd, glideEnd)
    }

    func offset(at now: TimeInterval) -> CGSize {
      guard let glide else { return .zero }
      let p = NativeMermaidAnimator.ramp(from: glide.start, to: glide.start + NativeMermaidAnimator.glideSeconds, at: now)
      let remaining = 1 - p
      return CGSize(width: glide.from.width * remaining, height: glide.from.height * remaining)
    }

    func state(at now: TimeInterval) -> NativeMermaidPieceState {
      var result = NativeMermaidPieceState(offset: offset(at: now))
      if let enter {
        switch enter.kind {
        case .node:
          let p = NativeMermaidAnimator.ramp(from: enter.start, to: enter.start + NativeMermaidAnimator.nodeEnterSeconds, at: now)
          result.alpha = p
          result.scale = NativeMermaidAnimator.nodeInitialScale + (1 - NativeMermaidAnimator.nodeInitialScale) * p
        case .edge:
          result.edgeProgress = NativeMermaidAnimator.ramp(
            from: enter.start,
            to: enter.start + NativeMermaidAnimator.edgeDrawSeconds,
            at: now
          )
          result.labelAlpha = NativeMermaidAnimator.ramp(
            from: enter.start + NativeMermaidAnimator.edgeLabelDelaySeconds,
            to: enter.start + NativeMermaidAnimator.edgeDrawSeconds,
            at: now
          )
        case .frame, .chrome:
          result.alpha = NativeMermaidAnimator.ramp(
            from: enter.start,
            to: enter.start + NativeMermaidAnimator.frameEnterSeconds,
            at: now
          )
        }
      }
      return result
    }
  }

  private var tracks: [String: PieceTrack] = [:]
  private var previousOrigins: [String: CGPoint] = [:]

  // Explicit and nonisolated (swiftlang/swift#88036; see `ConnectionMonitor`).
  nonisolated deinit {}

  var isAnimating: Bool { !tracks.isEmpty }

  /// Timestamp when the last active track finishes, or `nil` when idle.
  var latestEndTime: TimeInterval? {
    tracks.values.map(\.endTime).max()
  }

  nonisolated static func easeOutCubic(_ t: Double) -> CGFloat {
    let clamped = max(0, min(1, t))
    let inv = 1 - clamped
    return CGFloat(1 - inv * inv * inv)
  }

  private nonisolated static func enterDuration(for kind: RuneMermaidPieceKind) -> TimeInterval {
    switch kind {
    case .node: nodeEnterSeconds
    case .edge: edgeDrawSeconds
    case .frame, .chrome: frameEnterSeconds
    }
  }

  private nonisolated static func ramp(from start: TimeInterval, to end: TimeInterval, at now: TimeInterval) -> CGFloat {
    guard end > start else { return 1 }
    return easeOutCubic((now - start) / (end - start))
  }

  /// Clears all piece history and active tracks (used on cell reuse across different messages).
  func reset() {
    tracks.removeAll(keepingCapacity: true)
    previousOrigins.removeAll(keepingCapacity: true)
  }

  /// Diffs `scene` against the previous scene's keyed pieces.
  /// When `animated` is `false` (still history diagram, Reduce Motion, or paused timeline), snaps immediately.
  func update(to scene: RuneMermaidScene, animated: Bool, now: TimeInterval) {
    update(
      pieces: scene.pieces.compactMap { piece in
        piece.key.isEmpty ? nil : PieceSnapshot(key: piece.key, kind: piece.kind, origin: piece.bounds.origin)
      },
      animated: animated,
      now: now
    )
  }

  func update(pieces: [PieceSnapshot], animated: Bool, now: TimeInterval) {
    var nextOrigins: [String: CGPoint] = [:]
    nextOrigins.reserveCapacity(pieces.count)
    for piece in pieces where !piece.key.isEmpty {
      nextOrigins[piece.key] = piece.origin
    }
    defer { previousOrigins = nextOrigins }

    if !animated {
      tracks.removeAll(keepingCapacity: true)
      return
    }

    for piece in pieces where !piece.key.isEmpty {
      if let previousOrigin = previousOrigins[piece.key] {
        let originChanged = abs(piece.origin.x - previousOrigin.x) > 0.01
          || abs(piece.origin.y - previousOrigin.y) > 0.01
        if originChanged {
          let existingOffset = tracks[piece.key]?.offset(at: now) ?? .zero
          let visualOrigin = CGPoint(
            x: previousOrigin.x + existingOffset.width,
            y: previousOrigin.y + existingOffset.height
          )
          let delta = CGSize(
            width: visualOrigin.x - piece.origin.x,
            height: visualOrigin.y - piece.origin.y
          )
          if abs(delta.width) > 0.5 || abs(delta.height) > 0.5 {
            var track = tracks[piece.key] ?? PieceTrack()
            track.glide = (delta, now)
            tracks[piece.key] = track
          } else {
            tracks[piece.key]?.glide = nil
          }
        }
      } else {
        tracks[piece.key] = PieceTrack(enter: (piece.kind, now))
      }
    }

    tracks = tracks.filter { key, track in
      nextOrigins[key] != nil && (track.enter != nil || track.glide != nil) && track.endTime > now
    }
  }

  /// Evaluates piece states for frame timestamp `now` and clears finished tracks.
  /// Once every track completes, `isAnimating` becomes `false` so `TimelineView` pauses.
  func evaluate(at now: TimeInterval) -> [String: NativeMermaidPieceState] {
    guard !tracks.isEmpty else { return [:] }
    var result: [String: NativeMermaidPieceState] = [:]
    result.reserveCapacity(tracks.count)
    var finishedKeys: [String] = []
    for (key, track) in tracks {
      if track.endTime <= now {
        finishedKeys.append(key)
      } else {
        result[key] = track.state(at: now)
      }
    }
    for key in finishedKeys {
      tracks.removeValue(forKey: key)
    }
    return result
  }

  /// Clears any tracks finished by `now` without allocating a state dictionary (offscreen fallback).
  func settleIfFinished(at now: TimeInterval) {
    tracks = tracks.filter { $0.value.endTime > now }
  }
}

/// Identifies a specific diagram slot across cell reuse so state never leaks between messages.
private struct DiagramScope: Equatable {
  let occurrence: String
  let blockID: Int
}

/// Owns lazily-allocated streaming identity and animator state across open→closed transitions
/// within one `DiagramScope`, resetting cleanly if a `UICollectionViewCell` is reused.
@MainActor
private final class NativeMermaidCardController {
  let animator = NativeMermaidAnimator()
  var scope: DiagramScope?
  private let streamIDStorage = Atomic<UInt64>(0)

  var activeStreamID: UInt64 { streamIDStorage.load(ordering: .relaxed) }
  var hasActiveStream: Bool { activeStreamID != 0 }

  /// Resets animator and drops any prior Rust stream when this card is reused for a new block.
  func syncScope(_ next: DiagramScope) -> Bool {
    guard scope != next else { return false }
    dropStream()
    animator.reset()
    scope = next
    return true
  }

  /// Lazily allocates a `streamID` only when live `.growing` streaming actually starts.
  func ensureStreamID() -> UInt64 {
    let current = activeStreamID
    if current != 0 { return current }
    let next = NativeMermaidCache.nextStreamID()
    streamIDStorage.store(next, ordering: .relaxed)
    return next
  }

  /// Marks the stream settled after Rust's `mode: .settled` already evicted `StreamStore`.
  func markSettled() {
    streamIDStorage.store(0, ordering: .relaxed)
  }

  func dropStream() {
    let id = streamIDStorage.exchange(0, ordering: .relaxed)
    if id != 0 {
      NativeMermaidCache.dropStream(id)
    }
  }

  // Explicit and nonisolated (swiftlang/swift#88036; see `ConnectionMonitor`).
  nonisolated deinit {
    let id = streamIDStorage.exchange(0, ordering: .relaxed)
    if id != 0 {
      NativeMermaidCache.dropStream(id)
    }
  }
}

/// Native CoreGraphics / SwiftUI `Canvas` Mermaid diagram card backed by `RuneMermaidEngine`.
///
/// Streams live as lines arrive when `isStreaming` is `true`, keeps existing pieces steady,
/// animates new nodes/edges/frames at up to 120 Hz via `TimelineView` (paused at 0% idle CPU
/// once settled), opens the zoomable vector-PDF `TranscriptImagePreview` on tap, and falls back
/// to `MermaidDiagramCard` (Pele) for closed diagrams unsupported by `RuneMermaidEngine`.
struct NativeMermaidCard: View {
  let source: String
  var blockID: Int = 0
  var isStreaming: Bool = false
  var onPreview: (TranscriptImagePreview) -> Void = { _ in }

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.transcriptTimelineGate) private var timelineGate
  @Environment(\.agentImageOccurrence) private var occurrence

  @State private var controllerSlot = MadeOnce<NativeMermaidCardController>()
  @State private var rendered: RenderedScene?
  @State private var unsupportedSource: String?
  @State private var animationEndTime: TimeInterval?
  /// Marks the hosting row revised before any async height change or fallback.
  @State private var row = AgentImageRowAnchor()

  private struct RenderedScene {
    let scope: DiagramScope
    let source: String
    let dark: Bool
    let scene: RuneMermaidScene
    let streamingMinHeight: CGFloat
  }

  private var controller: NativeMermaidCardController {
    controllerSlot.make { NativeMermaidCardController() }
  }

  private var currentScope: DiagramScope {
    DiagramScope(occurrence: occurrence, blockID: blockID)
  }

  private var isDark: Bool { colorScheme == .dark }
  private var mediaID: String { MermaidCacheKey(source: source, theme: isDark ? .dark : .light).mediaID }
  private var diagramType: String {
    activeScene?.diagramType ?? MermaidSyntax.diagramType(source) ?? "Mermaid"
  }

  private var isUnsupportedClosed: Bool {
    guard !isStreaming else { return false }
    return unsupportedSource == source || NativeMermaidCache.cachedUnsupported(source: source)
  }

  /// Keeps streaming layout height and top-alignment steady across the 1-frame open→closed
  /// handoff until `.settled` commits.
  private var isHoldingStreamLayout: Bool {
    isStreaming || (controller.scope == currentScope && controller.hasActiveStream)
  }

  /// Synchronously available scene for frame-1 drawing without cross-cell or cross-theme flashes.
  private var activeScene: RuneMermaidScene? {
    let scope = currentScope
    if let rendered,
       rendered.scope == scope,
       rendered.dark == isDark,
       rendered.source == source || isHoldingStreamLayout {
      return rendered.scene
    }
    guard !isStreaming else { return nil }
    return NativeMermaidCache.cachedAnyWidth(source: source, dark: isDark)
  }

  private var effectiveStreamingMinHeight: CGFloat {
    guard isHoldingStreamLayout, let rendered, rendered.scope == currentScope else { return 0 }
    return rendered.streamingMinHeight
  }

  private var cardLayout: NativeMermaidCardLayout {
    let scene = activeScene
    let warm = scene == nil ? NativeMermaidCache.warmGeometry(source: source) : nil
    return NativeMermaidCardLayout(
      scene: scene,
      warmGeometry: warm,
      streamingMinHeight: effectiveStreamingMinHeight,
      isStreaming: isHoldingStreamLayout
    )
  }

  private var accessibilityValueText: String {
    if activeScene == nil {
      return "\(diagramType), loading"
    }
    return isStreaming ? "\(diagramType), updating" : diagramType
  }

  var body: some View {
    Group {
      if isUnsupportedClosed {
        MermaidDiagramCard(source: source, onPreview: onPreview)
      } else {
        card
      }
    }
    .background { AgentImageRowAnchor.Placement(anchor: row) }
  }

  private struct RenderTaskID: Equatable {
    let scope: DiagramScope
    let source: String
    let dark: Bool
    let isStreaming: Bool
    let widthBucket: Int
  }

  private var card: some View {
    let scene = activeScene
    let surfaceColor = scene.map { Color(cgColor: $0.surface.cgColor) } ?? Color(.secondarySystemBackground)
    let borderColor = scene.map { Color(cgColor: $0.surfaceBorder.cgColor) } ?? Color(.separator).opacity(0.45)
    let shape = RoundedRectangle(cornerRadius: TranscriptMetrics.cardCornerRadius, style: .continuous)

    return cardLayout {
      GeometryReader { proxy in
        canvasContent(width: proxy.size.width, height: proxy.size.height, scene: scene)
      }
    }
    .background(surfaceColor, in: shape)
    .overlay {
      shape.strokeBorder(borderColor, lineWidth: 0.5)
    }
    .clipShape(shape)
    .contentShape(.contextMenuPreview, shape)
    .contextMenu {
      Button("View Source", systemImage: "chevron.left.forwardslash.chevron.right") {
        showSource()
      }
      Button("Copy Source", systemImage: "doc.on.doc") {
        MermaidSourceActions.copy(source)
      }
    }
    .task(id: animationEndTime) {
      guard let endTime = animationEndTime else { return }
      guard await TranscriptTextReveal.wait(until: endTime) else { return }
      controller.animator.settleIfFinished(at: AnimationTimeScale.referenceTime())
      if !controller.animator.isAnimating {
        animationEndTime = nil
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Diagram")
    .accessibilityValue(accessibilityValueText)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { Task { await open() } }
    .accessibilityAction(named: "View Source") { showSource() }
    .accessibilityIdentifier("mermaid-diagram")
    .onDisappear {
      controller.dropStream()
    }
  }

  @ViewBuilder
  private func canvasContent(width: CGFloat, height: CGFloat, scene: RuneMermaidScene?) -> some View {
    let scope = currentScope
    let taskID = RenderTaskID(
      scope: scope,
      source: source,
      dark: isDark,
      isStreaming: isStreaming,
      widthBucket: NativeMermaidCache.widthBucket(width)
    )
    // Short-circuit before reading `@Observable timelineGate.isPaused` so settled cards
    // never register Observation tracking on drawer/sheet/background transitions.
    let isScopeAnimating = animationEndTime != nil && controller.scope == scope
    let paused = !isScopeAnimating || timelineGate?.isPaused == true
    let topAligned = isHoldingStreamLayout
    let isZoomHidden = MermaidSourceActions.isZoomHidden(mediaID)
    let zoomSize = scene.map {
      NativeMermaidDrawing.zoomSourceSize(for: $0, in: CGSize(width: width, height: height))
    } ?? CGSize(width: width, height: height)

    ZStack {
      if let scene {
        Button {
          Task { await open() }
        } label: {
          TimelineView(.animation(paused: paused)) { timeline in
            Canvas(opaque: true, rendersAsynchronously: false) { ctx, size in
              let states = paused
                ? [:]
                : controller.animator.evaluate(at: AnimationTimeScale.referenceTime(timeline.date))
              ctx.withCGContext { cg in
                NativeMermaidDrawing.draw(
                  scene: scene,
                  in: CGRect(origin: .zero, size: size),
                  context: cg,
                  dark: isDark,
                  topAligned: topAligned,
                  pieceStates: states
                )
              }
            }
          }
          .opacity(isZoomHidden ? 0 : 1) // tap-target: ok full-screen media zooms out of this diagram; it's back when the viewer closes
        }
        .buttonStyle(.plain)
        .transcriptDragSource(
          .nativeMermaid(scene: scene, dark: isDark, scale: displayScale, name: "diagram.png"),
          cornerRadius: TranscriptMetrics.cardCornerRadius,
          surface: .card
        )
      } else {
        ProgressView()
      }
    }
    .frame(width: width, height: height)
    .background(alignment: topAligned ? .top : .center) {
      Color.clear
        .frame(width: zoomSize.width, height: zoomSize.height)
        .mediaZoomSource(
          id: mediaID,
          cornerRadius: zoomSize.width >= width - 1 && zoomSize.height >= height - 1
            ? TranscriptMetrics.cardCornerRadius
            : 0
        )
    }
    .task(id: taskID) {
      await loadScene(availableWidth: max(width, 64), scope: scope)
    }
  }

  private func loadScene(availableWidth: CGFloat, scope: DiagramScope) async {
    if controller.syncScope(scope), animationEndTime != nil {
      withoutAnimation {
        animationEndTime = nil
      }
    }

    let dark = isDark
    let canAnimate = !reduceMotion && timelineGate?.isPaused != true

    if isStreaming {
      let streamID = controller.ensureStreamID()
      guard let next = await NativeMermaidCache.renderStreaming(
        source: source,
        dark: dark,
        maxWidth: availableWidth,
        mode: .growing,
        streamID: streamID
      ), !Task.isCancelled else { return }

      commitScene(
        next,
        scope: scope,
        dark: dark,
        availableWidth: availableWidth,
        previousHeight: cardLayout.height(forWidth: availableWidth),
        isStreamingCommit: true,
        animated: canAnimate
      )
      return
    }

    // Settled or still closed diagram.
    let settlingStreamID = controller.activeStreamID
    let nextScene: RuneMermaidScene?
    if settlingStreamID != 0 {
      nextScene = await NativeMermaidCache.renderStreaming(
        source: source,
        dark: dark,
        maxWidth: availableWidth,
        mode: .settled,
        streamID: settlingStreamID
      )
    } else {
      nextScene = await NativeMermaidCache.render(source: source, dark: dark, maxWidth: availableWidth)
    }
    guard !Task.isCancelled else { return }

    // Capture the held height before clearing the stream so settling shorter marks the row revised.
    let previousHeight = cardLayout.height(forWidth: availableWidth)
    if settlingStreamID != 0 {
      controller.markSettled()
    }

    guard let nextScene else {
      row.revised()
      withoutAnimation {
        unsupportedSource = source
        animationEndTime = nil
      }
      return
    }

    commitScene(
      nextScene,
      scope: scope,
      dark: dark,
      availableWidth: availableWidth,
      previousHeight: previousHeight,
      isStreamingCommit: false,
      animated: settlingStreamID != 0 && canAnimate
    )
  }

  private func commitScene(
    _ next: RuneMermaidScene,
    scope: DiagramScope,
    dark: Bool,
    availableWidth: CGFloat,
    previousHeight: CGFloat,
    isStreamingCommit: Bool,
    animated: Bool
  ) {
    let baseHeight = NativeMermaidDrawing.cardHeight(
      for: next,
      availableWidth: availableWidth,
      maxHeight: MermaidDiagramCard.maxHeight,
      isStreaming: isStreamingCommit
    )
    let nextHeight = isStreamingCommit
      ? min(MermaidDiagramCard.maxHeight, max(effectiveStreamingMinHeight, baseHeight))
      : baseHeight
    if abs(nextHeight - previousHeight) >= 0.5 {
      row.revised()
    }
    let now = AnimationTimeScale.referenceTime()
    controller.animator.update(to: next, animated: animated, now: now)
    withoutAnimation {
      rendered = RenderedScene(
        scope: scope,
        source: source,
        dark: dark,
        scene: next,
        streamingMinHeight: isStreamingCommit ? nextHeight : 0
      )
      animationEndTime = controller.animator.latestEndTime
    }
  }

  private func withoutAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
  }

  /// Opens the full-screen zoomable viewer backed by a crisp vector PDF render.
  private func open() async {
    guard let scene = activeScene else { return }
    let dark = isDark
    let scale = displayScale
    let screen = MermaidRenderer.activeScreenSize
    let full = await Task.detached(priority: .userInitiated) {
      NativeMermaidDrawing.viewerImage(scene: scene, dark: dark, scale: scale, screen: screen)
    }.value
    guard let full else { return }
    onPreview(TranscriptImagePreview(id: mediaID, image: full, label: "Diagram, \(diagramType)"))
  }

  private func showSource() {
    MermaidDiagramCard.presentSource(source: source, mediaID: mediaID, reduceMotion: reduceMotion)
  }
}

/// Sizes `NativeMermaidCard` to its offered width and aspect-fitted height, holding
/// monotonic height while streaming and matching `NativeMermaidDrawing.cardHeight` on warm hits.
private struct NativeMermaidCardLayout: Layout {
  let scene: RuneMermaidScene?
  let warmGeometry: NativeMermaidCache.WarmGeometry?
  let streamingMinHeight: CGFloat
  let isStreaming: Bool

  func height(forWidth width: CGFloat) -> CGFloat {
    if let scene {
      let fitted = NativeMermaidDrawing.cardHeight(
        for: scene,
        availableWidth: width,
        maxHeight: MermaidDiagramCard.maxHeight,
        isStreaming: isStreaming
      )
      return isStreaming ? min(MermaidDiagramCard.maxHeight, max(fitted, streamingMinHeight)) : fitted
    }
    if let warmGeometry {
      return NativeMermaidDrawing.cardHeight(
        width: warmGeometry.width,
        height: warmGeometry.height,
        cardPad: warmGeometry.cardPad,
        title: warmGeometry.title,
        availableWidth: width,
        maxHeight: MermaidDiagramCard.maxHeight,
        isStreaming: false
      )
    }
    if streamingMinHeight > 0 {
      return min(MermaidDiagramCard.maxHeight, max(streamingMinHeight, 44))
    }
    return MermaidDiagramCard.placeholderHeight
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? 320
    return CGSize(width: width, height: height(forWidth: width))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}