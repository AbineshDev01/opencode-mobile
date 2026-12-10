import SwiftUI
import UIKit

/// Window-space copies owned by one send, independent of cell reuse and server
/// attachment IDs. The outgoing order is the wire order; probes use that index
/// after the server replaces the phone's UUIDs.
@MainActor @Observable
final class SentImageFlight {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  struct Tile {
    let index: Int
    let view: UIView
    let origin: CGRect
    var destination: CGRect
    var destinationClip: CGRect = .infinite
    let radius: CGFloat
  }

  private struct Flight {
    var tiles: [Tile]
    var reducesMotion: Bool
    weak var content: UIView?
    weak var cell: UICollectionViewCell?
    var remainder: UIView?
    var trace: [[Double]] = []
    var progress: CGFloat = 0
    var handoffReadyAt: CFTimeInterval?
    var handoffStarted: CFTimeInterval?
  }

  private struct RememberedOrigin {
    let offsetFromBottomLeft: CGPoint
    let size: CGSize
  }

  /// Maximum time `handOff` waits for Core Animation's presented copy and
  /// destination frames to align before starting the cross-fade anyway.
  static let handoffAlignmentTimeout: CFTimeInterval = 0.25

  static func alignmentTolerance(for window: UIWindow) -> CGFloat {
    1.0 / max(1, window.traitCollection.displayScale) + 0.01
  }

  @ObservationIgnored private var sources: [UUID: WeakSource] = [:]
  @ObservationIgnored private var rememberedOrigins: [RememberedOrigin] = []
  @ObservationIgnored private var prepared: [Tile] = []
  @ObservationIgnored private(set) var didSkipAllPrepared = false
  @ObservationIgnored private var flights: [String: Flight] = [:]
  @ObservationIgnored private(set) var reducesMotion = false
  /// Only send boundaries invalidate SwiftUI; per-frame geometry stays private.
  private(set) var isSending = false
  var preparedSnapshot: UIView? { prepared.first?.view }
  var isActive: Bool { !prepared.isEmpty || !flights.isEmpty }
#if DEBUG
  private let traces = ProcessInfo.processInfo.arguments.contains("-lab-sent-image-trace")
  @ObservationIgnored private var traceWindow = LabTraceWindow(identifier: "sent-image-trace", label: "Sent image flight trace")
#endif

  private struct WeakSource { weak var view: UIView? }

  func register(_ view: UIView, id: UUID) {
    sources = sources.filter { $0.value.view != nil }
    sources[id] = WeakSource(view: view)
  }

  /// Records visible thumbnail rects relative to the composer's bottom-leading
  /// corner before an async send (inline dictation ↑) clears the row, without
  /// holding window overlays while dictation is still finishing.
  func rememberSources(_ attachments: [OpenCodeOutgoingAttachment], relativeTo composer: CGRect) {
    rememberedOrigins = []
    guard !composer.isEmpty else { return }
    let bounds = composer.insetBy(dx: -2, dy: -2)
    var recorded: [RememberedOrigin] = []
    for attachment in attachments.filter(\.isImage) {
      guard let source = sources[attachment.id]?.view,
            let window = source.window,
            Self.isVisiblyOpaque(source, in: window) else { continue }
      let frame = Self.visibleFrame(source, in: window)
      guard !frame.isEmpty,
            window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
            bounds.contains(frame) else { continue }
      recorded.append(RememberedOrigin(
        offsetFromBottomLeft: CGPoint(x: frame.minX - composer.minX, y: frame.minY - composer.maxY),
        size: frame.size
      ))
    }
    rememberedOrigins = recorded
  }

  func clearRememberedSources() {
    rememberedOrigins = []
  }

  func prepare(_ attachments: [OpenCodeOutgoingAttachment], reduceMotion: Bool) {
    defer { isSending = isActive }
    rememberedOrigins = []
    cancelPrepared()
    reducesMotion = reduceMotion
    var skipped: [String] = []
    defer {
      if !attachments.isEmpty {
        Self.probe("prepare copies=\(prepared.count) skipped=\(skipped.joined(separator: "+"))")
      }
    }
    for (index, attachment) in attachments.filter(\.isImage).enumerated() {
      guard let source = sources[attachment.id]?.view else { skipped.append("source"); continue }
      guard let window = source.window else { skipped.append("window"); continue }
      guard let image = MediaReferenceResolver.thumbnail(
        id: attachment.id.uuidString, data: attachment.data, mediaHash: attachment.mediaHash
      ) else { skipped.append("image"); continue }
      let frame = Self.visibleFrame(source, in: window)
      // A horizontally scrolled-away thumbnail must not fly across the screen.
      guard !frame.isEmpty, window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { skipped.append("offscreen"); continue }
      prepared.append(makeTile(index: index, image: image, frame: frame, radius: PhotoFlights.slotRadius, in: window))
    }
    didSkipAllPrepared = attachments.contains(where: \.isImage) && prepared.isEmpty
  }

  /// Fallback for sends the composer didn't snapshot as they left (dictation ↑,
  /// hold-to-talk release, deferred sends after uploads, Share Sheet). Prefers
  /// still-visible registered sources inside `composer`, then remembered inline
  /// dictation rects, then slot frames laid out inside `composer`.
  func prepare(
    _ attachments: [OpenCodeImageAttachment],
    from composer: CGRect,
    in window: UIView,
    reduceMotion: Bool
  ) {
    defer { isSending = isActive }
    let saved = rememberedOrigins
    rememberedOrigins = []
    cancelPrepared()
    reducesMotion = reduceMotion
    guard !attachments.isEmpty, !composer.isEmpty else { return }
    let fallbackSide = min(PhotoFlights.slotSide, max(composer.height - 8, 36))
    let inset = PhotoFlightLayout.firstSlotX
    let spacing = PhotoFlights.slotSpacing
    let maxX = max(composer.minX + inset, composer.maxX - inset - fallbackSide)
    let fallbackTop = min(composer.minY + inset, composer.midY - fallbackSide / 2)
    var skipped: [String] = []
    defer {
      Self.probe("prepare-fallback copies=\(prepared.count) skipped=\(skipped.joined(separator: "+"))")
    }
    for (index, attachment) in attachments.enumerated() {
      guard let image = MediaReferenceResolver.thumbnail(for: attachment) else { skipped.append("image"); continue }
      let frame: CGRect
      let radius: CGFloat
      if let live = liveSourceFrame(for: attachment, inside: composer, in: window) {
        frame = live
        radius = PhotoFlights.slotRadius
      } else if saved.count == attachments.count {
        let origin = saved[index]
        let restored = CGRect(
          x: composer.minX + origin.offsetFromBottomLeft.x,
          y: composer.maxY + origin.offsetFromBottomLeft.y,
          width: origin.size.width,
          height: origin.size.height
        )
        if !restored.isEmpty, window.bounds.contains(CGPoint(x: restored.midX, y: restored.midY)) {
          frame = restored
          radius = PhotoFlights.slotRadius
        } else {
          let x = min(composer.minX + inset + CGFloat(index) * (fallbackSide + spacing), maxX)
          frame = CGRect(x: x, y: fallbackTop, width: fallbackSide, height: fallbackSide)
          radius = min(PhotoFlights.slotRadius, fallbackSide / 2)
        }
      } else {
        let x = min(composer.minX + inset + CGFloat(index) * (fallbackSide + spacing), maxX)
        frame = CGRect(x: x, y: fallbackTop, width: fallbackSide, height: fallbackSide)
        radius = min(PhotoFlights.slotRadius, fallbackSide / 2)
      }
      guard !frame.isEmpty, window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { skipped.append("offscreen"); continue }
      prepared.append(makeTile(index: index, image: image, frame: frame, radius: radius, in: window))
    }
  }

  private func makeTile(index: Int, image: UIImage, frame: CGRect, radius: CGFloat, in window: UIView) -> Tile {
    let copy = UIView()
    let picture = UIImageView(image: image)
    picture.contentMode = .scaleAspectFill
    picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    copy.clipsToBounds = true
    copy.layer.cornerCurve = .continuous
    copy.layer.cornerRadius = radius
    ComposerSendTransition.installSnapshot(copy, frame: frame, in: window)
    picture.frame = copy.bounds
    copy.addSubview(picture)
#if DEBUG
    MotionProbe.register("sentImage.\(index)", view: copy) { view in
      view.window.map { [MotionProbe.sample("copy", layer: view.layer, in: $0)] } ?? []
    }
    if traces, let hostWindow = window as? UIWindow { traceWindow.install(in: hostWindow); traceWindow.value = "[]" }
#endif
    return Tile(index: index, view: copy, origin: frame, destination: frame, radius: radius)
  }

  /// Matches only a registered composer thumbnail with the exact outgoing attachment UUID,
  /// so unrelated draft attachments (Share Sheet or deferred upload sends) are never hijacked.
  private func liveSourceFrame(for attachment: OpenCodeImageAttachment, inside composer: CGRect, in window: UIView) -> CGRect? {
    guard let uuid = UUID(uuidString: attachment.id),
          let view = sources[uuid]?.view,
          view.window === window,
          Self.isVisiblyOpaque(view, in: window)
    else { return nil }
    let frame = Self.visibleFrame(view, in: window)
    let bounds = composer.insetBy(dx: -2, dy: -2)
    guard !frame.isEmpty,
          window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
          bounds.contains(frame)
    else { return nil }
    return frame
  }

  /// Start at the current slot. The bottom inset still includes the outgoing
  /// attachments here, so projecting to the scroll limit aims above the screen.
  func begin(in cell: UICollectionViewCell, itemID: String) -> Bool {
    defer { isSending = isActive }
    guard !prepared.isEmpty else { return false }
    finish(itemID)
    var tiles: [Tile] = []
    for var tile in prepared {
      guard let window = tile.view.superview,
            let marker = cell.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: tile.index)),
            marker.window === window else {
        tile.view.removeFromSuperview()
        continue
      }
      tile.destination = Self.visibleFrame(marker, in: window)
      tiles.append(tile)
    }
    Self.probe("begin copies=\(prepared.count) landing=\(tiles.count)")
    prepared = []
    guard !tiles.isEmpty else { return false }
    cell.contentView.alpha = 0
    flights[itemID] = Flight(tiles: tiles, reducesMotion: reducesMotion, content: cell.contentView, cell: cell)
    step(itemID, in: cell, progress: 0)
    return true
  }

  func isLanded(_ itemID: String) -> Bool {
    guard let flight = flights[itemID] else { return true }
    return flight.handoffStarted != nil || flight.reducesMotion || flight.progress == 1
  }

  /// Reveal the live pixels under an aligned copy, then fade the copy.
  /// A snapshot captured at send time can still be dimmed as pending after the
  /// real message has promoted, causing a brightness flash at retirement.
  func handOff(_ itemID: String, at now: CFTimeInterval = AnimationTimeScale.shared.now()) -> Bool {
    guard var flight = flights[itemID] else { return true }
    // Keyboard and scroll layout can move again after our display-link step.
    // Wait for Core Animation to display a matching pair of rects within one
    // physical pixel before revealing; once the fade begins, never stall it
    // mid-way, and bound the alignment wait so `isSending` can never strand.
    if flight.handoffStarted == nil {
      let readyAt = flight.handoffReadyAt ?? now
      flight.handoffReadyAt = readyAt
      let timedOut = now - readyAt >= Self.handoffAlignmentTimeout
      if !timedOut && !flight.tiles.allSatisfy({ tile in
        guard let marker = flight.cell?.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: tile.index)),
              let window = marker.window else { return true }
        let tolerance = Self.alignmentTolerance(for: window)
        let layer = marker.layer.presentation() ?? marker.layer
        let target = layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
        let copy = (tile.view.layer.presentation() ?? tile.view.layer).frame
        return abs(copy.minX - target.minX) <= tolerance && abs(copy.minY - target.minY) <= tolerance
          && abs(copy.width - target.width) <= tolerance && abs(copy.height - target.height) <= tolerance
      }) {
        flights[itemID] = flight
        return false
      }
      if timedOut { Self.probe("handoff timeout") }
      flight.handoffStarted = now
    }
    let start = flight.handoffStarted ?? now
    let duration = max(Motion.reducedDuration.value, 0.001)
    let elapsed = now - start
    let progress: CGFloat = elapsed >= duration - 1e-6 ? 1 : min(1, max(0, elapsed / duration))
    flight.content?.alpha = 1
    flight.remainder?.alpha = 0
    for tile in flight.tiles { tile.view.alpha = 1 - progress }
    flights[itemID] = flight
    return progress == 1
  }

  /// `lift` raises every photo's aim with the words the text flight holds level.
  func step(_ itemID: String, in cell: UICollectionViewCell?, progress: CGFloat, lift: CGFloat = 0) {
    guard var flight = flights[itemID] else { return }
    flight.progress = min(1, max(0, progress))
    let handingOff = flight.handoffStarted != nil
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if let cell, cell.sendLandingMarker(itemID: itemID + SendLandingProbe.surfacesSuffix) != nil {
      if flight.content !== cell.contentView {
        flight.content?.alpha = 1
        flight.content = cell.contentView
      }
      if !handingOff { cell.contentView.alpha = 0 }
      flight.cell = cell
    }
    if let remainder = flight.remainder {
      if let cell = flight.cell, let window = remainder.superview {
        remainder.frame = cell.convert(cell.bounds, to: window).offsetBy(dx: 0, dy: -lift)
      }
      if !handingOff { remainder.alpha = progress }
    }
    for index in flight.tiles.indices {
      if let cell = flight.cell,
         let marker = cell.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: flight.tiles[index].index)),
         let window = flight.tiles[index].view.superview, marker.window === window {
        // Match the text flight: converge on the visible slot as the composer
        // and follower move, rather than a future inset that can change late.
        flight.tiles[index].destination = Self.visibleFrame(marker, in: window)
        let scrollClip = Self.scrollClip(marker, in: window)
        flight.tiles[index].destinationClip = (!scrollClip.isNull && !scrollClip.isInfinite) ? scrollClip : .infinite
      }
      var tile = flight.tiles[index]
      // The bubble and every photo use the same spring progress. A second
      // rect spring would lag the bubble, especially while the list scrolls.
      let p = flight.progress
      let destination = tile.destination.offsetBy(dx: 0, dy: -lift)
      let frame = ComposerSendTransition.interpolate(tile.origin, destination, p)
      tile.view.frame = flight.reducesMotion || handingOff ? tile.destination : frame
      tile.view.layer.cornerRadius = flight.reducesMotion ? TranscriptMetrics.cardCornerRadius
        : tile.radius + (TranscriptMetrics.cardCornerRadius - tile.radius) * p
      if !handingOff { tile.view.alpha = flight.reducesMotion ? progress : 1 }
      // Four photos live in a horizontal strip. Meet its clipping boundary as
      // well as the image frame, so a copy cannot hang over the transcript gutter.
      let rawClip = tile.destinationClip
      if !rawClip.isNull && !rawClip.isInfinite {
        let clipProgress = flight.reducesMotion ? 1 : max(0, (p - 0.8) / 0.2)
        let destinationClip = rawClip.offsetBy(dx: 0, dy: flight.reducesMotion || handingOff ? 0 : -lift)
        let full = tile.view.frame.union(destinationClip)
        let clip = ComposerSendTransition.interpolate(full, destinationClip, clipProgress)
        if !clip.isNull && !clip.isInfinite,
           clip.minX.isFinite, clip.minY.isFinite, clip.width.isFinite, clip.height.isFinite {
          let mask = (tile.view.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
          mask.path = UIBezierPath(rect: clip.offsetBy(dx: -tile.view.frame.minX, dy: -tile.view.frame.minY)).cgPath
          tile.view.layer.mask = mask
        } else {
          tile.view.layer.mask = nil
        }
      } else {
        tile.view.layer.mask = nil
      }
      flight.tiles[index] = tile
#if DEBUG
      if traces, flight.trace.count < 960 {
        flight.trace.append(sample(tile, progress: progress, cell: flight.cell, itemID: itemID))
      }
#endif
    }
    flights[itemID] = flight
  }

  /// An image-only send can still contain files, a location, or a steering
  /// label. Keep those pixels while the row is hidden for the flying images.
  func carryRemainder(in cell: UICollectionViewCell, itemID: String) {
    guard var flight = flights[itemID], let window = flight.tiles.first?.view.superview,
          let snapshot = cell.snapshotView(afterScreenUpdates: true) else { return }
    snapshot.frame = cell.convert(cell.bounds, to: window)
    maskImages(in: snapshot, band: cell.bounds, cell: cell, itemID: itemID)
    ComposerSendTransition.installSnapshot(snapshot, frame: snapshot.frame, alpha: 0, in: window)
    // Images stay above the remainder's cut-outs while its other content fades in.
    for tile in flight.tiles { window.bringSubviewToFront(tile.view) }
    flight.remainder = snapshot
    flights[itemID] = flight
  }

  /// The old surface-band snapshot still carries files and location cards;
  /// punch the image slots out so each image has exactly one visible owner.
  func maskImages(in snapshot: UIView, band: CGRect, cell: UICollectionViewCell, itemID: String) {
    guard let flight = flights[itemID] else { return }
    let path = UIBezierPath(rect: snapshot.bounds)
    for tile in flight.tiles {
      if let marker = cell.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: tile.index)) {
        path.append(UIBezierPath(rect: marker.convert(marker.bounds, to: cell).offsetBy(dx: -band.minX, dy: -band.minY)))
      }
    }
    let mask = CAShapeLayer()
    mask.path = path.cgPath
    mask.fillRule = .evenOdd
    snapshot.layer.mask = mask
  }

  func finish(_ itemID: String) {
    defer { isSending = isActive }
    guard let flight = flights.removeValue(forKey: itemID) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
#if DEBUG
    if traces {
      var frames = flight.trace
      for tile in flight.tiles {
        if let marker = flight.cell?.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: tile.index)),
           let window = marker.window {
          var landed = tile
          landed.destination = Self.visibleFrame(marker, in: window)
          frames.append(sample(landed, progress: 1, cell: flight.cell, itemID: itemID))
        }
      }
      if let data = try? JSONSerialization.data(withJSONObject: frames) { traceWindow.value = String(data: data, encoding: .utf8) }
    }
#endif
    flight.content?.alpha = 1
    flight.remainder?.removeFromSuperview()
    for tile in flight.tiles { tile.view.removeFromSuperview() }
  }

  func dissolvePrepared(_ token: UIView?) {
    defer { isSending = isActive }
    guard let first = prepared.first, first.view === token else { return }
    let tiles = prepared
    prepared = []
    Motion.microOut.animate(reduceMotion: MotionReduce.isEnabled) {
      for tile in tiles { tile.view.alpha = 0 }
    } completion: { _ in
      for tile in tiles { tile.view.removeFromSuperview() }
    }
  }

  func cancelPrepared() {
    for tile in prepared { tile.view.removeFromSuperview() }
    prepared = []
    didSkipAllPrepared = false
    isSending = isActive
  }

  /// Keep flying image copies above text bubble/chrome snapshots installed after `prepare`.
  func bringToFront(_ itemID: String) {
    guard let flight = flights[itemID] else { return }
    for tile in flight.tiles { tile.view.superview?.bringSubviewToFront(tile.view) }
  }

  func cancel() {
    rememberedOrigins = []
    cancelPrepared()
    for id in Array(flights.keys) { finish(id) }
  }

  /// Model geometry already contains this frame's scroll-follow step. Only
  /// replace an ancestor's model transform when Core Animation is animating it
  /// (keyboard / cell movement), rather than reading last frame's entire tree.
  static func visibleFrame(_ view: UIView, in window: UIView) -> CGRect {
    var rect = view.bounds
    var node: CALayer = view.layer
    while node !== window.layer, let parent = node.superlayer {
      let shown = node.animationKeys()?.isEmpty == false ? node.presentation() ?? node : node
      let bounds = shown.bounds
      let anchor = shown.anchorPoint
      var transform = CATransform3DGetAffineTransform(shown.transform)
      transform.tx += shown.position.x
      transform.ty += shown.position.y
      rect = rect.offsetBy(dx: -bounds.minX - bounds.width * anchor.x,
                           dy: -bounds.minY - bounds.height * anchor.y).applying(transform)
      node = parent
    }
    return rect
  }

  private static func isVisiblyOpaque(_ view: UIView, in window: UIView) -> Bool {
    var node: CALayer? = view.layer
    while let layer = node, layer !== window.layer {
      let shown = layer.animationKeys()?.isEmpty == false ? layer.presentation() ?? layer : layer
      if shown.isHidden || shown.opacity <= 0.05 { return false }
      node = layer.superlayer
    }
    return true
  }

  private static func scrollClip(_ marker: UIView, in window: UIView) -> CGRect {
    var clip = window.bounds
    var ancestor = marker.superview
    while let view = ancestor, view !== window {
      if view is UIScrollView, view.clipsToBounds {
        clip = clip.intersection(visibleFrame(view, in: window))
        if clip.isNull || clip.isInfinite { return .null }
      }
      ancestor = view.superview
    }
    return clip
  }

#if DEBUG
  private func sample(_ tile: Tile, progress: CGFloat, cell: UICollectionViewCell?, itemID: String) -> [Double] {
    let frame = tile.view.frame
    let marker = cell?.sendLandingMarker(itemID: SendLandingProbe.imageID(itemID, index: tile.index))
    let target = marker.flatMap { marker in marker.window.map { window in
      let layer = marker.layer.presentation() ?? marker.layer
      return layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
    }} ?? tile.destination
    let layer = tile.view.layer.presentation() ?? tile.view.layer
    let drawn = layer.frame
    return [Double(tile.index), Double(progress), Double(frame.minX), Double(frame.minY), Double(frame.width), Double(frame.height),
            Double(tile.destination.minX), Double(tile.destination.minY), Double(tile.destination.width), Double(tile.destination.height),
            CACurrentMediaTime(), Double(drawn.minX), Double(drawn.minY), Double(drawn.width), Double(drawn.height),
            Double(target.minX), Double(target.minY), Double(target.width), Double(target.height)]
  }
#endif
}

struct SentImageSource: UIViewRepresentable {
  let id: UUID
  let flight: SentImageFlight
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    return view
  }
  func updateUIView(_ view: UIView, context: Context) { flight.register(view, id: id) }
}

/// The outgoing SwiftUI row can remain mounted while its layout contracts.
/// Copies already own its pixels, so the retiring row must stay transparent.
struct SentImageDeparture: ViewModifier {
  let flight: SentImageFlight

  func body(content: Content) -> some View {
    content
      .opacity(flight.isSending ? 0 : 1)
      .allowsHitTesting(!flight.isSending)
      .accessibilityHidden(flight.isSending)
      .animation(nil, value: flight.isSending)
  }
}

extension SentImageFlight {
  /// On-device evidence (`MotionProbe`, DEBUG phone builds): whether a send's
  /// photos flew, and if not, which step dropped them. Nothing in Release.
  static func probe(_ event: @autoclosure () -> String) {
#if DEBUG
    MotionProbe.burst("sentImage", event: event())
#endif
  }
}

extension SendLandingProbe {
  static func imageID(_ messageID: String, index: Int) -> String { messageID + "#image-\(index)" }
}

nonisolated extension TranscriptTunables {
  static let sendImageDuration = Tunable<Double>("transcript.send.imageDuration", "Image send duration", default: 0.55, in: 0.25...1.2, step: 0.01)
}
