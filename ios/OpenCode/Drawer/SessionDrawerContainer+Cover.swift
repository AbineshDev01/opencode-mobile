import UIKit

extension SessionDrawerViewController {
  /// Settings or What’s New over Home hides the card and drawer from the
  /// reader but not from UIKit: while it covers them completely and at rest
  /// (`SettingsCover`), `ScreenCoveredTrait` tells their running animations
  /// (the transcript's orbs and pulses) to pause.
  func notifyDrawerWillHide() {
    guard isViewLoaded else { return }
    NotificationCenter.default.post(name: DrawerListController.drawerWillHide, object: drawerHost.view)
  }

  func setDrawerAvailable(_ available: Bool) {
    if available, let pendingDrawer {
      drawerHost.rootView = pendingDrawer
      self.pendingDrawer = nil
    }
    let shows = available && drawerHost.view.isHidden
    let hides = !available && !drawerHost.view.isHidden
    if hides { notifyDrawerWillHide() }
    if drawerHost.view.isHidden == available { drawerHost.view.isHidden = !available }
    if drawerDimView.isHidden == available { drawerDimView.isHidden = !available }
    if drawerHost.view.isUserInteractionEnabled != available { drawerHost.view.isUserInteractionEnabled = available }
    if available, drawerHost.view.alpha != 1 { drawerHost.view.alpha = 1 }
    if shows { NotificationCenter.default.post(name: DrawerListController.drawerWillShow, object: drawerHost.view) }
  }

  /// Called every frame the drawer moves: each value is set only when it
  /// flips, so a drag doesn't churn the accessibility tree at 120 Hz.
  func applyAccessibilityAndHitTesting(drawerProgress progress: CGFloat) {
    let away = progress > 0
    if dimmingView.isUserInteractionEnabled != away { dimmingView.isUserInteractionEnabled = away }
    if dimmingView.isAccessibilityElement != away { dimmingView.isAccessibilityElement = away }
    let top = pageStack.topView
    if top.accessibilityElementsHidden != away { top.accessibilityElementsHidden = away }
    let drawerHidden = sidebarShown != nil ? !sidebarVisible : progress == 0
    if drawerHost.view.accessibilityElementsHidden != drawerHidden { drawerHost.view.accessibilityElementsHidden = drawerHidden }
    let modal = progress == 1
    if view.accessibilityViewIsModal != modal { view.accessibilityViewIsModal = modal }
  }

  var displayCornerRadius: CGFloat {
    guard let window = view.window else { return 0 }
    return DrawerCorner.displayRadius(
      screen: window.screen.bounds.size,
      hasHomeIndicator: window.safeAreaInsets.bottom > 0,
      idiom: traitCollection.userInterfaceIdiom
    )
  }

  var catchUpCornerRadius: CGFloat {
    CatchUpMetrics.cornerRadius
  }

  func setScreenCovered(_ covered: Bool) {
    guard covered != traitOverrides.contains(ScreenCoveredTrait.self) else { return }
    if covered {
      notifyDrawerWillHide()
      traitOverrides.isScreenCovered = true
    } else {
      traitOverrides.remove(ScreenCoveredTrait.self)
    }
    updateTraitsIfNeeded()
  }
}

final class DrawerCoverView: UIView {
  var onActivate: () -> Void = {}

  override func accessibilityActivate() -> Bool {
    onActivate()
    return true
  }
}
