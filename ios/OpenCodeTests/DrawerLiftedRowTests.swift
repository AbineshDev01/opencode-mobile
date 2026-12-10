import CoreGraphics
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// The drawer's own lifted row (OC-600): where a cancelled release still
/// lands, and its tunable shadow.
@MainActor
struct DrawerLiftedRowTests {
  private let window = CGRect(x: 0, y: 0, width: 440, height: 956)
  private let list = CGRect(x: 0, y: 0, width: 300, height: 956)

  private func lands(_ x: CGFloat, _ y: CGFloat) -> Bool {
    DrawerPinDrag.landsOnCancel(at: CGPoint(x: x, y: y), list: list, headerBottom: 120, footerTop: 870, window: window)
  }

  @Test func aCancelledReleaseOverTheHeaderOrFooterLands() {
    #expect(lands(150, 52))
    #expect(lands(150, 119))
    #expect(lands(150, 900))
    #expect(lands(320, 52), "A little past the column's edge still counts")
  }

  @Test func anyOtherCancelSpringsBack() {
    // Escape with the finger over the list's body.
    #expect(!lands(150, 400))
    #expect(!lands(150, 120))
    #expect(!lands(150, 870))
    // Off the window, above or below.
    #expect(!lands(150, -10))
    #expect(!lands(150, 970))
    // Beside the list's column.
    #expect(!lands(380, 52))
  }

  @Test func theShadowFollowsItsTunables() {
    let store = TuningStore.shared
    DrawerTunables.register(in: store)
    let wasEnabled = store.isEnabled
    store.setEnabled(true)
    let keys = [DrawerTunables.pinLiftShadowY.key, DrawerTunables.pinLiftShadowRadius.key]
    defer {
      keys.forEach(store.reset)
      store.setEnabled(wasEnabled)
    }
    let view = DrawerLiftedRowView(image: UIImage(), raised: true)
    view.apply(lift: 1)
    #expect(view.layer.shadowOffset == CGSize(width: 0, height: 6))
    #expect(view.layer.shadowRadius == 14)
    TuningStore.shared.set(DrawerTunables.pinLiftShadowY.key, to: .number(10))
    TuningStore.shared.set(DrawerTunables.pinLiftShadowRadius.key, to: .number(20))
    view.apply(lift: 1)
    #expect(view.layer.shadowOffset == CGSize(width: 0, height: 10))
    #expect(view.layer.shadowRadius == 20)
  }

  @Test func aPinnedSlotNeverTrapsOnANonFinitePosition() {
    let slot = { (y: CGFloat, current: Int?) in
      DrawerPinDrag.slotIndex(for: y, firstPinY: 100, stride: 60, maxK: 3, currentK: current)
    }
    #expect(slot(100, nil) == 0)
    #expect(slot(225, nil) == 2)
    #expect(slot(10_000, nil) == 3, "Below the band: the last slot")
    #expect(slot(-10_000, nil) == 0, "Above the band: the first slot")
    #expect(slot(.nan, 2) == 2, "A torn-down drag keeps its slot")
    #expect(slot(.infinity, nil) == 0)
    #expect(DrawerPinDrag.slotIndex(for: 200, firstPinY: -.infinity, stride: 60, maxK: 3, currentK: 1) == 1)
    #expect(slot(.greatestFiniteMagnitude, nil) == 3)
  }
  @Test func closingDrawerMidHoldRemovesWindowLiftViewAndResumesList() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    defer {
      DrawerRowInteraction.Coordinator.cancelAllHeld()
      window.isHidden = true
      window.rootViewController = nil
    }

    let pinDrag = DrawerPinDrag()
    var rowHeld = false
    let rowView = DrawerRowInteraction.DrawerRowView(frame: CGRect(x: 16, y: 120, width: 268, height: 52))
    rowView.onHeld = { rowHeld = $0 }
    root.view.addSubview(rowView)

    let interaction = DrawerRowInteraction(
      sessionID: "ses_1",
      pinDrag: pinDrag,
      select: {},
      pressed: {},
      menu: { UIMenu(children: []) },
      lifted: { _ in },
      reducedMotion: true
    )
    let coordinator = DrawerRowInteraction.Coordinator(row: interaction)
    DrawerRowInteraction.install(on: rowView, coordinator: coordinator)

    #expect(coordinator.hold(rowView))
    #expect(rowHeld)
    #expect(window.subviews.contains { $0 is DrawerLiftView })
    pinDrag.holdsList = true

    // Closing the drawer when no UIDragSession started (hadActiveDrag == false) must still clear held views!
    pinDrag.cancelDrag(immediate: true)
    #expect(!window.subviews.contains { $0 is DrawerLiftView })
    #expect(!rowHeld)
    #expect(!pinDrag.holdsList)

    // Hidden drawer rejects late holds so nothing can spawn after close.
    root.view.isHidden = true
    #expect(!coordinator.hold(rowView))
    #expect(!window.subviews.contains { $0 is DrawerLiftView })

    // LiftTouchObserver fires ended(false) once on touchesEnded + reset(), and ended(true) on mid-touch reset().
    var events: [Bool] = []
    let observer = DrawerRowInteraction.LiftTouchObserver(
      began: { _, _ in },
      ended: { cancelled in events.append(cancelled) }
    )
    observer.touchesBegan([], with: UIEvent())
    observer.touchesEnded([], with: UIEvent())
    observer.reset()
    #expect(events == [false])

    events.removeAll()
    observer.touchesBegan([], with: UIEvent())
    observer.reset()
    #expect(events == [true])
  }

  @Test func liftedRowLandingWithNonFiniteTargetNeverStalls() throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
    window.isHidden = false
    defer { window.isHidden = true }

    let lifted = DrawerLiftedRow(
      id: "ses_nan",
      image: UIImage(),
      raised: true,
      frame: CGRect(x: 20, y: 100, width: 260, height: 52),
      finger: CGPoint(x: 150, y: 126),
      grab: .zero,
      window: window,
      reducedMotion: true
    )
    defer { lifted.remove() }
    lifted.follow(CGPoint(x: CGFloat.nan, y: CGFloat.infinity), at: 1)
    #expect(lifted.view.center.x.isFinite && lifted.view.center.y.isFinite)
    lifted.beginLanding(toward: CGPoint(x: CGFloat.nan, y: CGFloat.infinity))
    let settled = lifted.step(dt: 1.0 / 60.0, target: CGPoint(x: CGFloat.nan, y: 0))
    #expect(lifted.view.center.x.isFinite && lifted.view.center.y.isFinite)
    #expect(settled)
  }
}
