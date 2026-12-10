import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// Verifies `SessionPageStack` matches `SessionDrawerContainer`'s exact paired
/// card language:
/// - `topSurfaceView` (`host.view`) clips to continuous `DrawerCorner` inside
///   an unclipped outer container carrying a matching rounded `shadowPath`.
/// - `cardScrimView` (`DrawerScrim.color`) lives inside the clipped sliding
///   `topSurfaceView` with `alpha = progress` (muting/lifting the sliding card
///   while off-screen or dragged right, clearing to `0` at rest).
/// - `dimView` (`DrawerDim.color`) sits over the receding parent page beneath
///   with `DrawerDim.alpha(progress:maximum:)` (darkening the layer beneath).
/// - Clean resets at rest, 2-deep stacking, trait updates, `TouchRecovery`,
///   and `Reduce Motion` quiescence.
@MainActor
@Suite(.serialized) struct SessionPageStackTests {
  private final class Harness {
    let window: UIWindow
    let owner = UIViewController()
    let card: UIView
    let root: UIView
    let ceiling: UIView
    let stack: SessionPageStack

    init(reducedMotion: Bool = false) throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.rootViewController = owner
      window.isHidden = false
      owner.view.frame = window.bounds
      owner.view.layoutIfNeeded()

      card = UIView(frame: window.bounds)
      root = UIView(frame: card.bounds)
      ceiling = UIView(frame: card.bounds)
      owner.view.addSubview(card)
      card.addSubview(root)
      card.addSubview(ceiling)

      stack = SessionPageStack(owner: owner, card: card, root: root, ceiling: ceiling)
      stack.reducedMotion = reducedMotion
    }

    var displayRadius: CGFloat {
      DrawerCorner.displayRadius(
        screen: window.screen.bounds.size,
        hasHomeIndicator: window.safeAreaInsets.bottom > 0,
        idiom: card.traitCollection.userInterfaceIdiom
      )
    }

    var dimMaximum: CGFloat {
      DrawerDim.maximum(for: card.traitCollection)
    }

    func expectedDim(progress: CGFloat) -> CGFloat {
      DrawerDim.alpha(progress: progress, maximum: dimMaximum)
    }

    var width: CGFloat { card.bounds.width }

    func close() {
      stack.finishTransition()
      window.isHidden = true
      window.rootViewController = nil
    }
  }

  private static func assertRoundedPath(_ path: CGPath?, bounds: CGRect, radius: CGFloat) throws {
    let shadowPath = try #require(path, "moving page should set a shadowPath")
    #expect(shadowPath.boundingBox.equalTo(bounds))
    if radius > 4 {
      #expect(!shadowPath.contains(CGPoint(x: 1, y: 1)), "rounded shadowPath should exclude outer corner square")
      #expect(!shadowPath.contains(CGPoint(x: 1, y: bounds.height - 1)), "bottom-left corner should be rounded")
      #expect(shadowPath.contains(CGPoint(x: bounds.midX, y: bounds.midY)))
    }
  }

  private static func assertSettledFlat(container: UIView, surface: UIView, dim: UIView, cardScrim: UIView) {
    #expect(container.transform == .identity)
    #expect(container.layer.shadowOpacity == 0)
    #expect(container.layer.shadowPath == nil)
    #expect(surface.layer.cornerRadius == 0)
    #expect(!surface.clipsToBounds, "resting fullscreen page must not pay clip cost")
    #expect(dim.superview == nil)
    #expect(dim.alpha == 0)
    #expect(cardScrim.superview == nil)
    #expect(cardScrim.alpha == 0)
  }

  @Test func pushDragAndPopApplyDrawerCornerShadowDimAndCardScrim() async throws {
    let harness = try Harness()
    defer { harness.close() }
    let stack = harness.stack
    let expectedRadius = harness.displayRadius
    let width = harness.width

    #expect(stack.dimView.backgroundColor == DrawerDim.color)
    #expect(!stack.dimView.isUserInteractionEnabled)
    #expect(!stack.dimView.isAccessibilityElement)
    #expect(stack.cardScrimView.backgroundColor == DrawerScrim.color)
    #expect(!stack.cardScrimView.isUserInteractionEnabled)
    #expect(!stack.cardScrimView.isAccessibilityElement)

    // Animated push reveals parent beneath DrawerDim (transparent at offset == width)
    // and overlays the entering card inside its clipped surface with DrawerScrim (alpha == 1).
    stack.update([SessionStackPage(id: 1, view: AnyView(Color.blue))])
    let container = stack.topView
    let surface = stack.topSurfaceView
    #expect(container !== surface, "shadow wrapper must be separate from clipped hosted surface")
    #expect(!container.clipsToBounds, "shadow wrapper must remain unclipped so drop shadow renders")
    #expect(surface.layer.cornerCurve == .continuous)
    #expect(surface.layer.cornerRadius == expectedRadius)
    #expect(surface.clipsToBounds == (expectedRadius > 0))
    #expect(stack.dimView.superview === harness.card)
    #expect(stack.cardScrimView.superview === surface, "cardScrim lives inside clipped topSurfaceView")
    #expect(surface.subviews.last === stack.cardScrimView, "cardScrim overlays hosted content")
    #expect(!harness.root.isHidden)
    #expect(abs(container.transform.tx - width) < 0.01)
    #expect(abs(stack.dimView.alpha) < 0.001, "at offset == width parent dim starts transparent")
    #expect(abs(stack.cardScrimView.alpha - 1) < 0.001, "at offset == width cardScrim starts fully opaque")
    #expect(container.layer.shadowOpacity == 0)
    try Self.assertRoundedPath(container.layer.shadowPath, bounds: container.bounds, radius: expectedRadius)

    // Settling at rest clears corner radius, clipping, shadow, card scrim, and parent dim.
    stack.finishTransition()
    #expect(harness.root.isHidden)
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)

    // Interactive back-pan rounds on .began even at zero translation:
    // parent dim starts at DrawerDim.maximum, sliding card scrim starts at 0.
    stack.backPan(.began, translation: 0)
    #expect(surface.layer.cornerRadius == expectedRadius)
    #expect(surface.clipsToBounds == (expectedRadius > 0))
    #expect(stack.dimView.superview === harness.card)
    #expect(stack.cardScrimView.superview === surface)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0)) < 0.001)
    #expect(abs(stack.cardScrimView.alpha) < 0.001)
    #expect(abs(container.layer.shadowOpacity - SessionPageStack.shadowOpacity) < 0.001)
    try Self.assertRoundedPath(container.layer.shadowPath, bounds: container.bounds, radius: expectedRadius)

    // Mid-drag: parent dim follows DrawerDim.alpha, sliding card scrim follows progress linearly.
    let half = width * 0.5
    stack.backPan(.changed, translation: half)
    #expect(surface.layer.cornerRadius == expectedRadius)
    #expect(abs(container.transform.tx - half) < 0.01)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0.5)) < 0.001)
    #expect(abs(stack.cardScrimView.alpha - 0.5) < 0.001)
    #expect(abs(container.layer.shadowOpacity - SessionPageStack.shadowOpacity * 0.5) < 0.001)
    #expect(abs(harness.root.transform.tx - (-width * SessionPageStack.parallax * 0.5)) < 0.01)

    // Switching userInterfaceStyle mid-drag recomputes DrawerDim.maximum immediately.
    harness.card.overrideUserInterfaceStyle = .dark
    harness.card.layoutIfNeeded()
    let darkDim = DrawerDim.alpha(progress: 0.5, maximum: DrawerTunables.dimDark.value)
    #expect(abs(stack.dimView.alpha - darkDim) < 0.001)
    harness.card.overrideUserInterfaceStyle = .light
    harness.card.layoutIfNeeded()
    let lightDim = DrawerDim.alpha(progress: 0.5, maximum: DrawerTunables.dimLight.value)
    #expect(abs(stack.dimView.alpha - lightDim) < 0.001)
    harness.card.overrideUserInterfaceStyle = .unspecified
    harness.card.layoutIfNeeded()

    // Dragging back to 0 while finger is still down keeps display corners.
    stack.backPan(.changed, translation: 0)
    #expect(surface.layer.cornerRadius == expectedRadius)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0)) < 0.001)
    #expect(abs(stack.cardScrimView.alpha) < 0.001)

    // Releasing past halfway commits pop and keeps corners rounded while animating out.
    stack.backPan(.changed, translation: width * 0.75)
    stack.backPan(.ended, translation: width * 0.75, velocity: 400)
    #expect(surface.layer.cornerRadius == expectedRadius)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0.75)) < 0.001)
    #expect(abs(stack.cardScrimView.alpha - 0.75) < 0.001)

    // Landing the pop removes the page and clears dim, card scrim, and root transform.
    stack.finishTransition()
    #expect(stack.depth == 0)
    #expect(!harness.root.isHidden)
    #expect(harness.root.transform == .identity)
    #expect(stack.dimView.superview == nil)
    #expect(stack.dimView.alpha == 0)
    #expect(stack.cardScrimView.superview == nil)
    #expect(stack.cardScrimView.alpha == 0)

    // Programmatic pop rounds from frame 0 before spring ticks.
    stack.update([SessionStackPage(id: 2, view: AnyView(Color.green))])
    stack.finishTransition()
    let popContainer = stack.topView
    let popSurface = stack.topSurfaceView
    #expect(stack.popTop())
    #expect(popSurface.layer.cornerRadius == expectedRadius)
    #expect(popSurface.clipsToBounds == (expectedRadius > 0))
    #expect(stack.cardScrimView.superview === popSurface)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0)) < 0.001)
    #expect(abs(stack.cardScrimView.alpha) < 0.001)
    #expect(abs(popContainer.layer.shadowOpacity - SessionPageStack.shadowOpacity) < 0.001)
    try Self.assertRoundedPath(popContainer.layer.shadowPath, bounds: popContainer.bounds, radius: expectedRadius)
    stack.finishTransition()
    #expect(stack.depth == 0)
    #expect(stack.dimView.superview == nil)
    #expect(stack.cardScrimView.superview == nil)
  }

  @Test func cancelledAndInterruptedDragsResetChromeCleanly() async throws {
    let harness = try Harness()
    defer { harness.close() }
    let stack = harness.stack
    let expectedRadius = harness.displayRadius

    stack.update([SessionStackPage(id: 1, view: AnyView(Color.blue))])
    stack.finishTransition()
    let container = stack.topView
    let surface = stack.topSurfaceView

    // Short cancelled drag keeps rounding while springing back, then resets flat.
    stack.backPan(.began, translation: 60)
    stack.backPan(.cancelled, translation: 60)
    #expect(surface.layer.cornerRadius == expectedRadius, "stays rounded while springing back")
    #expect(stack.cardScrimView.superview === surface)
    stack.finishTransition()
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    #expect(harness.root.isHidden)
    #expect(harness.root.transform == .identity)

    // Zero-distance cancel settles immediately without stranding chrome, dim, or card scrim.
    stack.backPan(.began, translation: 0)
    #expect(surface.layer.cornerRadius == expectedRadius)
    stack.backPan(.cancelled, translation: 0)
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    #expect(harness.root.isHidden)

    // Leftward release clamped at offset 0 settles flat without a stray spring tick.
    stack.backPan(.began, translation: 0)
    #expect(surface.layer.cornerRadius == expectedRadius)
    stack.backPan(.ended, translation: 0, velocity: -400)
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    #expect(harness.root.isHidden)

    // Interrupted mid-drag via finishTransition() clears everything.
    stack.backPan(.began, translation: 140)
    stack.backPan(.changed, translation: 180)
    stack.finishTransition()
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    #expect(harness.root.isHidden)

    // Stranded cardScrim caught by TouchRecovery releases back to flat rest.
    surface.addSubview(stack.cardScrimView)
    stack.cardScrimView.alpha = 0.4
    #expect(!stack.touchRecovery.sample(now: 0))
    #expect(stack.touchRecovery.sample(now: 2.01))
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)

    // Stranded corner chrome caught by TouchRecovery releases back to flat rest.
    surface.layer.cornerRadius = expectedRadius
    surface.clipsToBounds = expectedRadius > 0
    if expectedRadius > 0 {
      #expect(!stack.touchRecovery.sample(now: 10))
      #expect(stack.touchRecovery.sample(now: 12.01))
      Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    }
  }

  @Test func stackedTwoDeepSubagentPagesRoundTopScrimTopAndDimFirstChild() throws {
    let harness = try Harness()
    defer { harness.close() }
    let stack = harness.stack
    let expectedRadius = harness.displayRadius
    let width = harness.width

    // Push subagent 1 and settle.
    stack.update([SessionStackPage(id: 1, view: AnyView(Color.blue))])
    stack.finishTransition()
    let page1Container = stack.topView
    let page1Surface = stack.topSurfaceView

    // Push subagent 2 over subagent 1.
    stack.update([
      SessionStackPage(id: 1, view: AnyView(Color.blue)),
      SessionStackPage(id: 2, view: AnyView(Color.purple)),
    ])
    let page2Container = stack.topView
    let page2Surface = stack.topSurfaceView

    #expect(stack.depth == 2)
    #expect(harness.root.isHidden, "root remains hidden behind subagent 1")
    #expect(!page1Container.isHidden, "subagent 1 shows beneath subagent 2")
    #expect(page1Surface.layer.cornerRadius == 0, "parent subagent stays flat beneath dim")
    #expect(!page1Surface.clipsToBounds)
    #expect(page1Container.layer.shadowOpacity == 0)
    #expect(page2Surface.layer.cornerRadius == expectedRadius, "top subagent rounds")
    #expect(page2Surface.clipsToBounds == (expectedRadius > 0))
    #expect(stack.cardScrimView.superview === page2Surface, "cardScrim attaches only to top subagent")
    #expect(abs(stack.cardScrimView.alpha - 1) < 0.001)
    #expect(abs(stack.dimView.alpha) < 0.001)

    // DrawerDim overlay must sit strictly between page 1 and page 2.
    let subviews = harness.card.subviews
    let idx1 = try #require(subviews.firstIndex { $0 === page1Container })
    let idxDim = try #require(subviews.firstIndex { $0 === stack.dimView })
    let idx2 = try #require(subviews.firstIndex { $0 === page2Container })
    #expect(idx1 < idxDim && idxDim < idx2)

    // Settle on subagent 2: both pages flat and unclipped, both overlays removed.
    stack.finishTransition()
    #expect(page1Container.isHidden)
    Self.assertSettledFlat(container: page1Container, surface: page1Surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
    Self.assertSettledFlat(container: page2Container, surface: page2Surface, dim: stack.dimView, cardScrim: stack.cardScrimView)

    // Interactive drag on subagent 2 darkens subagent 1 with DrawerDim and lifts subagent 2 with DrawerScrim.
    let drag = width * 0.4
    stack.backPan(.began, translation: drag)
    #expect(harness.root.isHidden)
    #expect(harness.root.transform == .identity)
    #expect(!page1Container.isHidden)
    #expect(page1Surface.layer.cornerRadius == 0)
    #expect(!page1Surface.clipsToBounds)
    #expect(abs(page1Container.transform.tx - (-width * SessionPageStack.parallax * 0.6)) < 0.01)
    #expect(page2Surface.layer.cornerRadius == expectedRadius)
    #expect(stack.cardScrimView.superview === page2Surface)
    #expect(abs(stack.cardScrimView.alpha - 0.4) < 0.001)
    #expect(abs(stack.dimView.alpha - harness.expectedDim(progress: 0.4)) < 0.001)
    try Self.assertRoundedPath(page2Container.layer.shadowPath, bounds: page2Container.bounds, radius: expectedRadius)

    // Commit pop of subagent 2: lands cleanly flat on subagent 1.
    stack.backPan(.changed, translation: width * 0.8)
    stack.backPan(.ended, translation: width * 0.8, velocity: 500)
    stack.finishTransition()
    #expect(stack.depth == 1)
    #expect(stack.topView === page1Container)
    #expect(!page1Container.isHidden)
    #expect(harness.root.isHidden)
    Self.assertSettledFlat(container: page1Container, surface: page1Surface, dim: stack.dimView, cardScrim: stack.cardScrimView)
  }

  @Test func reduceMotionSkipsCornerRadiusShadowParallaxDimAndCardScrim() throws {
    let harness = try Harness(reducedMotion: true)
    defer { harness.close() }
    let stack = harness.stack
    let width = harness.width

    // Push under Reduce Motion cross-fades in place with no radius, shadow, dim, or card scrim.
    stack.update([SessionStackPage(id: 1, view: AnyView(Color.blue))])
    let container = stack.topView
    let surface = stack.topSurfaceView
    #expect(container.transform == .identity)
    #expect(surface.layer.cornerRadius == 0)
    #expect(!surface.clipsToBounds)
    #expect(container.layer.shadowOpacity == 0)
    #expect(container.layer.shadowPath == nil)
    #expect(stack.dimView.superview == nil)
    #expect(stack.cardScrimView.superview == nil)
    #expect(stack.cardScrimView.alpha == 0)
    stack.finishTransition()

    // Interactive drag tracks finger without rounding, shadow, parallax, dim, or card scrim.
    stack.backPan(.began, translation: width * 0.4)
    #expect(abs(container.transform.tx - width * 0.4) < 0.01)
    #expect(surface.layer.cornerRadius == 0)
    #expect(!surface.clipsToBounds)
    #expect(container.layer.shadowOpacity == 0)
    #expect(container.layer.shadowPath == nil)
    #expect(harness.root.transform == .identity)
    #expect(stack.dimView.alpha == 0)
    #expect(stack.cardScrimView.superview == nil)
    #expect(stack.cardScrimView.alpha == 0)
    stack.backPan(.cancelled, translation: width * 0.4)
    Self.assertSettledFlat(container: container, surface: surface, dim: stack.dimView, cardScrim: stack.cardScrimView)

    // Toggling Reduce Motion on mid-drag clears chrome, dim, and card scrim immediately.
    stack.reducedMotion = false
    stack.backPan(.began, translation: width * 0.4)
    #expect(surface.layer.cornerRadius == harness.displayRadius)
    #expect(stack.dimView.alpha > 0)
    #expect(stack.cardScrimView.superview === surface)
    #expect(abs(stack.cardScrimView.alpha - 0.4) < 0.001)
    stack.reducedMotion = true
    #expect(surface.layer.cornerRadius == 0)
    #expect(!surface.clipsToBounds)
    #expect(container.layer.shadowOpacity == 0)
    #expect(container.layer.shadowPath == nil)
    #expect(harness.root.transform == .identity)
    #expect(stack.dimView.alpha == 0)
    #expect(stack.cardScrimView.superview == nil)
    #expect(stack.cardScrimView.alpha == 0)
    stack.finishTransition()
  }
}