import ComposableArchitecture
import Testing
import UIKit
@testable import OpenCode

/// Geometry/ownership guards: the list may scroll independently, reuse cells,
/// or cancel a send, but each image has one owner and meets its live slot.
@MainActor
struct SentImageFlightTests {
  @Test(arguments: [1, 2, 4])
  func imageOnlySendKeepsItsPathWhenTheCellScrolls(_ count: Int) throws {
    let rig = try Rig(count: count)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    #expect(rig.transition.isPrepared, "An image-only send must prepare a flight")
    #expect(rig.transition.images.isSending)
    let sources = rig.snapshots
    #expect(sources.count == count)
    let origins = sources.map(\.frame)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    var previousY = origins.map(\.minY)
    // The follower has its own curve. Copies must travel upward continuously
    // and meet their actual slots even when the follower has not finished yet.
    for frame in 0...240 {
      let p = min(1, CGFloat(frame) / 120)
      rig.cell.frame.origin.y = 240 - 100 * (1 - pow(1 - p, 3))
      rig.transition.images.step("message", in: rig.cell, progress: p)
      #expect(rig.cell.contentView.alpha == 0)
      for index in 0..<count {
        #expect(sources[index].frame.minY <= previousY[index] + 0.01)
        previousY[index] = sources[index].frame.minY
        if frame == 240 {
          let marker = rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: index))!
          #expect(sources[index].frame == marker.convert(marker.bounds, to: rig.window))
        }
      }
    }
    rig.transition.finishLanding(itemID: "message")
    #expect(rig.cell.contentView.alpha == 1)
    #expect(sources.allSatisfy { $0.superview == nil })
    #expect(!rig.transition.isPrepared)
    #expect(!rig.transition.images.isSending)
  }

  @Test func cancellationAndReducedMotionLeaveNoSnapshots() throws {
    let rig = try Rig(count: 2)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: true, attachments: rig.attachments)
    #expect(rig.transition.isPrepared)
    let reducedCopies = rig.snapshots
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.stepLanding(itemID: "message", in: rig.cell, progress: 0.5)
    for (index, copy) in reducedCopies.enumerated() {
      let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: index)))
      #expect(copy.frame == marker.convert(marker.bounds, to: rig.window))
      #expect(copy.alpha == 0.5)
    }
    rig.transition.cancel()
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    rig.transition.dissolvePrepared(nil)
    #expect(rig.transition.isPrepared, "An absent stale token cannot dissolve an image-only send")
    let token = rig.transition.preparedSnapshot
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    rig.transition.dissolvePrepared(token)
    #expect(rig.transition.isPrepared, "A stale scheduled send cannot dissolve its replacement")
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.cancel()
    #expect(rig.cell.contentView.alpha == 1)
    #expect(rig.snapshots.isEmpty)
    #expect(!rig.transition.images.isSending)
  }

  @Test func liftedPhotosKeepTheirClipWithThem() throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copy = try #require(rig.snapshots.first)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    func clip(lift: CGFloat) throws -> CGRect {
      rig.transition.images.step("message", in: rig.cell, progress: 1, lift: lift)
      return try #require((copy.layer.mask as? CAShapeLayer)?.path?.boundingBoxOfPath)
    }
    let level = try clip(lift: 0)
    let levelY = copy.frame.minY
    let lifted = try clip(lift: 30)
    // The photo aims 30 pt higher, and its mask goes with it: nothing cut off.
    #expect(abs((levelY - copy.frame.minY) - 30) < 0.01)
    #expect(abs(lifted.minY - level.minY) < 0.01)
    #expect(abs(lifted.height - level.height) < 0.01)
    rig.transition.finishLanding(itemID: "message")
  }

  @Test func endpointFollowsLateSlotResize() throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copy = try #require(rig.snapshots.first)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.stepLanding(itemID: "message", in: rig.cell, progress: 0.5)
    let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: 0)))
    marker.frame = CGRect(x: 80, y: 20, width: 200, height: 200)
    rig.cell.frame.origin.y = 180
    rig.transition.images.step("message", in: rig.cell, progress: 1)
    #expect(rig.transition.images.isLanded("message"))
    #expect(copy.frame == marker.convert(marker.bounds, to: rig.window))
    rig.transition.finishLanding(itemID: "message")
    #expect(rig.cell.contentView.alpha == 1)
    #expect(copy.superview == nil)
  }

  @Test func missingDestinationDropsPreparedCopies() throws {
    let rig = try Rig(count: 2)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    #expect(!rig.transition.beginLanding(in: rig.cell, itemID: "not-this-message"))
    #expect(!rig.transition.isPrepared)
    #expect(rig.cell.contentView.alpha == 1)
    #expect(rig.snapshots.isEmpty)
  }

  @Test func photosShareBubbleProgressDuringKeyboardMovement() throws {
    let rig = try Rig(count: 2)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copies = rig.snapshots
    let origins = copies.map(\.frame)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    for p in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
      rig.cell.frame.origin.y = 240 + 100 * p
      rig.transition.stepLanding(itemID: "message", in: rig.cell, progress: p)
      for (index, copy) in copies.enumerated() {
        let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: index)))
        let target = marker.convert(marker.bounds, to: rig.window)
        let normalized = (copy.frame.minY - origins[index].minY) / (target.minY - origins[index].minY)
        #expect(abs(normalized - p) < 0.0001, "No per-photo delay or second spring may separate a photo from the send clock")
      }
    }
    #expect(rig.transition.images.isLanded("message"))
  }

  @Test func prepareResolvesCachedThumbnailViaMediaHashWhenDataIsEmpty() throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    let cache = DecodedImageCache()
    let hash = "sha256-restored-draft"
    let pngData = rig.attachments[0].data
    let restored = OpenCodeOutgoingAttachment(data: Data(), mime: "image/png", mediaHash: hash)
    let source = UIView(frame: CGRect(x: 16, y: 500, width: 76, height: 76))
    rig.controller.view.addSubview(source)
    rig.transition.images.register(source, id: restored.id)

    withDependencies {
      $0.transcriptImageCache = cache
    } operation: {
      // Warm under a different attachment ID so only `mediaHash` can match.
      _ = MediaReferenceResolver.thumbnail(id: "original-row", data: pngData, mediaHash: hash)
      rig.transition.prepare(reduceMotion: false, attachments: [restored])
    }

    #expect(rig.transition.isPrepared)
    #expect(rig.transition.images.isSending)
    #expect(rig.snapshots.count == 1)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.finishLanding(itemID: "message")
    #expect(!rig.transition.images.isSending)
  }

  @Test func fallbackPrepareBuildsTilesFromComposerFrameAndRememberedSources() throws {
    let rig = try Rig(count: 2)
    defer { rig.close() }
    // Folded/hidden composer sources must be ignored in favor of `composerFrame`.
    for source in rig.sources { source.alpha = 0 }
    let composer = CGRect(x: 12, y: 520, width: 350, height: 52)
    let sentImages = rig.attachments.enumerated().map { index, item in
      OpenCodeImageAttachment(id: "sent-\(index)", data: item.data, mime: item.mime)
    }

    rig.transition.images.prepare(sentImages, from: composer, in: rig.window, reduceMotion: false)
    #expect(rig.transition.isPrepared)
    #expect(rig.transition.images.isSending)
    let foldedCopies = rig.snapshots
    #expect(foldedCopies.count == 2)
    for copy in foldedCopies {
      #expect(composer.insetBy(dx: -1, dy: -1).contains(copy.frame))
    }
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.finishLanding(itemID: "message")
    #expect(rig.snapshots.isEmpty)

    // Unfolded inline dictation: remember source frames relative to composer bottom,
    // remove the source views (as happens when deferredSendReady clears the row),
    // shift composer down slightly, and confirm fallback lifts from remembered offsets.
    let expandedComposer = CGRect(x: 10, y: 492, width: 355, height: 140)
    for source in rig.sources { source.alpha = 1 }
    let expectedOrigins = rig.sources.map { $0.convert($0.bounds, to: rig.window) }
    rig.transition.images.rememberSources(rig.attachments, relativeTo: expandedComposer)
    for source in rig.sources { source.removeFromSuperview() }
    // Shrink composer height AND shift bottom edge up by 20 pt (e.g. keyboard shift).
    let shrunkComposer = CGRect(x: 10, y: 560, width: 355, height: 52)
    rig.transition.prepare(text: "Dictated caption", from: shrunkComposer, in: rig.window)
    rig.transition.images.prepare(sentImages, from: shrunkComposer, in: rig.window, reduceMotion: false)
    let restoredCopies = rig.snapshots.filter { !($0 is UILabel) }
    #expect(restoredCopies.count == 2)
    for (index, copy) in restoredCopies.enumerated() {
      #expect(abs(copy.frame.minX - expectedOrigins[index].minX) < 0.01)
      #expect(abs(copy.frame.minY - (expectedOrigins[index].minY - 20)) < 0.01)
      #expect(copy.frame.size == expectedOrigins[index].size)
    }

    // Z-order: with a text landing marker, flying image copies stay above bubble snapshots.
    rig.cell.frame.size.height = 120
    let bubbleMarker = SendLandingMarker(frame: CGRect(x: 30, y: 72, width: 160, height: 34))
    bubbleMarker.itemID = "message"
    bubbleMarker.backgroundColor = .green
    rig.cell.contentView.addSubview(bubbleMarker)
    rig.cell.layoutIfNeeded()
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    let subviews = rig.window.subviews
    let imageIndices = restoredCopies.compactMap { subviews.firstIndex(of: $0) }
    let nonImageSnapshotIndices = rig.snapshots
      .filter { view in !restoredCopies.contains(where: { $0 === view }) }
      .compactMap { subviews.firstIndex(of: $0) }
    let lowestImage = try #require(imageIndices.min())
    let highestNonImage = try #require(nonImageSnapshotIndices.max())
    #expect(lowestImage > highestNonImage, "Flying image copies must remain above bubble/chrome snapshots")
    rig.transition.finishLanding(itemID: "message")
    #expect(!rig.transition.images.isSending)
  }

  @Test func handOffCompletesUnderSubPixelDiscrepancy() async throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copy = try #require(rig.snapshots.first)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.images.step("message", in: rig.cell, progress: 1)

    // Introduce a ~1 physical pixel (3×) rounding discrepancy after landing.
    let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: 0)))
    marker.frame.origin.x += 0.33
    marker.frame.origin.y -= 0.33
    CATransaction.flush()
    try await Task.sleep(for: .milliseconds(30))

    let t0: CFTimeInterval = 100
    #expect(!rig.transition.images.handOff("message", at: t0))
    #expect(rig.cell.contentView.alpha == 1, "Sub-pixel 3× discrepancy must not stall handoff reveal")
    #expect(copy.alpha == 1)

    let duration = Motion.reducedDuration.value
    #expect(!rig.transition.images.handOff("message", at: t0 + duration * 0.5))
    #expect(copy.alpha > 0 && copy.alpha < 1)
    #expect(rig.transition.images.handOff("message", at: t0 + duration))
    #expect(copy.alpha == 0)
    rig.transition.finishLanding(itemID: "message")
    #expect(!rig.transition.images.isSending)
  }

  @Test func handOffFinishesOnceStartedEvenIfTargetMovesMidFade() async throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copy = try #require(rig.snapshots.first)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.images.step("message", in: rig.cell, progress: 1)
    CATransaction.flush()
    try await Task.sleep(for: .milliseconds(30))

    let t0: CFTimeInterval = 200
    #expect(!rig.transition.images.handOff("message", at: t0))
    #expect(rig.cell.contentView.alpha == 1)

    // Scroll / keyboard moves the target cell mid-fade.
    rig.cell.frame.origin.y += 120
    rig.transition.images.step("message", in: rig.cell, progress: 1)
    #expect(rig.cell.contentView.alpha == 1, "step() must not re-hide the cell during handoff")

    // Move target again before handOff reads presentation layers.
    let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: 0)))
    marker.frame.origin.y += 40

    let duration = Motion.reducedDuration.value
    #expect(rig.transition.images.handOff("message", at: t0 + duration))
    #expect(copy.alpha == 0)
    rig.transition.finishLanding(itemID: "message")
    #expect(!rig.transition.images.isSending)
  }

  @Test func handOffTimesOutCleanlyWhenTargetStaysOffset() throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))
    rig.transition.images.step("message", in: rig.cell, progress: 1)

    let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: 0)))
    marker.frame.origin.y += 40

    let t0: CFTimeInterval = 300
    let timeout = SentImageFlight.handoffAlignmentTimeout
    #expect(!rig.transition.images.handOff("message", at: t0))
    #expect(rig.cell.contentView.alpha == 0, "Should still wait for alignment before timeout")
    #expect(!rig.transition.images.handOff("message", at: t0 + timeout * 0.5))
    #expect(rig.cell.contentView.alpha == 0)

    // Once the alignment deadline passes, handoff starts and completes cleanly.
    let deadline = t0 + timeout
    #expect(!rig.transition.images.handOff("message", at: deadline))
    #expect(rig.cell.contentView.alpha == 1)
    #expect(rig.transition.images.handOff("message", at: deadline + Motion.reducedDuration.value))
    rig.transition.finishLanding(itemID: "message")
    #expect(!rig.transition.images.isSending)
    #expect(rig.snapshots.isEmpty)
  }

  @Test func nullScrollClipProducesNoNaNMask() throws {
    let rig = try Rig(count: 1)
    defer { rig.close() }
    let marker = try #require(rig.cell.sendLandingMarker(itemID: SendLandingProbe.imageID("message", index: 0)))
    let strip = UIScrollView(frame: CGRect(x: 2000, y: 0, width: 300, height: 80))
    strip.clipsToBounds = true
    marker.removeFromSuperview()
    marker.frame = CGRect(x: 0, y: 0, width: 68, height: 68)
    strip.addSubview(marker)
    rig.cell.contentView.addSubview(strip)
    rig.window.layoutIfNeeded()

    rig.transition.prepare(reduceMotion: false, attachments: rig.attachments)
    let copy = try #require(rig.snapshots.first)
    #expect(rig.transition.beginLanding(in: rig.cell, itemID: "message"))

    for p in [CGFloat(0), 0.5, 0.9, 1.0] {
      rig.transition.images.step("message", in: rig.cell, progress: p)
      if let box = (copy.layer.mask as? CAShapeLayer)?.path?.boundingBoxOfPath {
        #expect(!box.isNull && !box.isInfinite)
        #expect(box.minX.isFinite && box.minY.isFinite && box.width.isFinite && box.height.isFinite)
      }
    }
    #expect(copy.layer.mask == nil, "An offscreen scroll clip (.null) should clear the mask instead of producing NaN")

    // Once the horizontal strip enters the window, a finite clipping mask attaches.
    strip.frame = CGRect(x: 20, y: 0, width: 300, height: 80)
    rig.transition.images.step("message", in: rig.cell, progress: 1.0)
    let box = try #require((copy.layer.mask as? CAShapeLayer)?.path?.boundingBoxOfPath)
    #expect(box.minX.isFinite && box.minY.isFinite && box.width.isFinite && box.height.isFinite)
    rig.transition.finishLanding(itemID: "message")
  }

  private final class Rig {
    let window: UIWindow
    let oldKey: UIWindow?
    let controller = UIViewController()
    let transition = ComposerSendTransition()
    let cell = UICollectionViewCell(frame: CGRect(x: 10, y: 240, width: 370, height: 90))
    var attachments: [OpenCodeOutgoingAttachment] = []
    var sources: [UIView] = []
    var originalSubviews: Set<ObjectIdentifier> = []
    var snapshots: [UIView] { window.subviews.filter { !originalSubviews.contains(ObjectIdentifier($0)) } }

    init(count: Int) throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      oldKey = scene.windows.first(where: \.isKeyWindow)
      window = UIWindow(windowScene: scene)
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.addSubview(cell)
      let surfaces = SendLandingMarker(frame: cell.bounds)
      surfaces.itemID = "message" + SendLandingProbe.surfacesSuffix
      cell.contentView.addSubview(surfaces)
      for index in 0..<count {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { context in
          UIColor(hue: CGFloat(index) / 4, saturation: 0.8, brightness: 0.8, alpha: 1).setFill()
          context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let attachment = OpenCodeOutgoingAttachment(data: try #require(image.pngData()), mime: "image/png")
        attachments.append(attachment)
        let source = UIView(frame: CGRect(x: 10 + index * 80, y: 500, width: 76, height: 76))
        controller.view.addSubview(source)
        sources.append(source)
        transition.images.register(source, id: attachment.id)
        let marker = SendLandingMarker(frame: CGRect(x: 30 + index * 80, y: 0, width: 68, height: 68))
        marker.itemID = SendLandingProbe.imageID("message", index: index)
        marker.backgroundColor = .blue
        cell.contentView.addSubview(marker)
      }
      window.layoutIfNeeded()
      controller.view.layoutIfNeeded()
      originalSubviews = Set(window.subviews.map(ObjectIdentifier.init))
    }

    func close() {
      transition.cancel()
      window.isHidden = true
      window.rootViewController = nil
      oldKey?.makeKey()
    }
  }
}
