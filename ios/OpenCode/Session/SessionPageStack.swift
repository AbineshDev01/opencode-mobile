import SwiftUI
import UIKit

/// A screen pushed over the session (a subagent, or a web page), keyed by
/// its identity.
struct SessionStackPage {
  let id: Int
  let view: AnyView
  /// While true the stack's back pan stands aside on this page: a web page
  /// with its own history goes back through it with the web view's own edge
  /// swipe first, as Safari does.
  var yieldsBackSwipe: () -> Bool = { false }
}

/// Subagent screens pushed over the session inside the drawer's card, like a
/// navigation stack: a push slides the new screen in from the trailing edge
/// over its parent, which parallaxes and dims beneath; the back pan
/// (`BackPanGestureRecognizer`, from anywhere, under `BackSwipeRules`)
/// follows the finger and settles on the drawer's spring.
///
/// Covered screens stay mounted and in the window, only hidden once a
/// transition lands, so their transcript keeps its scroll position and
/// their tasks never end and restart (as a navigation push's disappearance
/// would): going back is instant.
@MainActor
final class SessionPageStack: NSObject {
  private final class Page {
    let id: Int
    /// Unclipped shadow wrapper inserted directly into `card`.
    let container: UIView
    /// Hosted SwiftUI surface clipped to `DrawerCorner` while moving.
    let host: UIHostingController<AnyView>
    var yieldsBackSwipe: () -> Bool
    var shadowBounds: CGRect?
    var shadowCornerRadius: CGFloat?

    init(id: Int, container: UIView, host: UIHostingController<AnyView>, yieldsBackSwipe: @escaping () -> Bool) {
      self.id = id
      self.container = container
      self.host = host
      self.yieldsBackSwipe = yieldsBackSwipe
    }
  }

  private unowned let owner: UIViewController
  private unowned let card: UIView
  private unowned let root: UIView
  /// Pages sit below this view (the drawer's scrim).
  private unowned let ceiling: UIView
  private var pages: [Page] = []
  /// Darkens the receding parent page beneath the sliding top card (`DrawerDim.color`).
  private let dim = UIView()
  /// Mutes and lifts the sliding top card inside its clipped surface (`DrawerScrim.color`).
  private let cardScrim = UIView()
  private let spring = BackSwipeSpring()
  /// The top page's leading edge: 0 in place, the card's width off screen.
  private var offset: CGFloat = 0
  private var dragStart: CGFloat = 0
  /// Pages already taken off by the reader, waiting for the state to follow.
  private var poppedIDs: Set<Int> = []
  /// What the running spring does when it lands (or is cut short).
  private var landing: (() -> Void)?
  /// Bumped whenever a transition takes over `landing` or lands it, so a
  /// superseded spring or fade never lands its successor.
  private var transitionGeneration = 0
  /// Suppresses `onPopped` when `update(_:)` supersedes an in-flight pop with arriving pages.
  private var suppressPopCallback = false
  /// A pop is animating out; the back pan waits for it.
  private var isPopping = false
  /// An interactive back pan owns the top page's offset.
  private var isDragging = false
  /// The top changed since the stack last rested: VoiceOver moves to it.
  private var topChanged = false
  /// A pop whose page has already left (off the edge or faded out) or a
  /// cancelled/interrupted transition or drag that stranded `dim`, `offset`,
  /// card chrome, or `isPopping`. Page touches themselves belong to the
  /// drawer's watch, which knows when it suspended them.
  lazy var touchRecovery = TouchRecovery(owner: .browser, inspect: { [weak self] in
    self?.stuckTransitionFault
  }, release: { [weak self] in self?.finishTransition() })

  private var stuckTransitionFault: TouchRecovery.Fault? {
    guard TouchRecovery.active(card), isEnabled(), pan.state != .began, pan.state != .changed else { return nil }
    if let top = pages.last {
      if isPopping {
        let drawn = top.container.layer.presentation()?.frame ?? top.container.frame
        let animationStopped = !spring.isRunning && (top.container.layer.animationKeys()?.isEmpty ?? true)
        if drawn.minX >= card.bounds.width - 1 || TouchRecovery.invisible(top.container) || animationStopped {
          return .init(.transition, top.host)
        }
      } else if !spring.isRunning, isDragging || offset > 0.5 || dim.superview != nil || hasActiveCardChrome {
        return .init(.transition, top.host)
      }
    } else if !spring.isRunning, isDragging || dim.superview != nil || cardScrim.superview != nil || cardScrim.alpha > 0 || root.isHidden || !root.transform.isIdentity || (isTopAccessible() && root.accessibilityElementsHidden) {
      return .init(.transition, root)
    }
    return nil
  }
  lazy var backPanRecovery = TouchRecovery.strandedPan(owner: .browser) { [weak self] in self?.pan }
  /// A push or pop took over while the reader was dragging: the rest of
  /// that drag is ignored.
  private var dragSuperseded = false
  private(set) lazy var pan: BackPanGestureRecognizer = {
    let pan = BackPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    pan.isActive = { [weak self] in
      self.map { $0.canGoBack && !$0.isPopping && $0.isEnabled() && $0.pages.last?.yieldsBackSwipe() != true } ?? false
    }
    pan.exclusionRoot = { [weak self] in self?.pages.last?.host.view }
    return pan
  }()

  var reducedMotion = false {
    didSet {
      guard reducedMotion != oldValue, !pages.isEmpty else { return }
      if isPageMoving || offset > 0 || dim.superview != nil || hasActiveCardChrome {
        layoutPages()
      }
    }
  }
  /// The reader went back until `depth` pages remain.
  var onPopped: (Int) -> Void = { _ in }
  /// Whether the back pan may run (not under the open drawer or Catch Up).
  var isEnabled: () -> Bool = { true }
  /// Whether the top page should expose its elements to VoiceOver (false while the phone drawer covers it).
  var isTopAccessible: () -> Bool = { true }
  /// A push or pop moved the screen on top.
  var onTopChanged: () -> Void = {}

  static let parallax = SettingsPresentation.parallax
  static let shadowOpacity: Float = 0.18
  static let shadowRadius: CGFloat = 10

  var depth: Int { pages.count }
  var canGoBack: Bool { !pages.isEmpty }
  /// The screen on top (unclipped shadow wrapper for pushed pages), or `root`.
  var topView: UIView { pages.last?.container ?? root }
  /// The hosted surface clipped to `DrawerCorner` while moving, or `root`.
  var topSurfaceView: UIView { pages.last?.host.view ?? root }
  /// Every page's container view, the session's first.
  var allViews: [UIView] { [root] + pages.map(\.container) }
  /// The `DrawerDim` overlay placed over the receding parent page while moving.
  var dimView: UIView { dim }
  /// The `DrawerScrim` overlay placed inside the sliding top card while moving.
  var cardScrimView: UIView { cardScrim }

  private var isPageMoving: Bool { isDragging || spring.isRunning || isPopping }
  private var prefersReducedMotion: Bool { reducedMotion || UIAccessibility.isReduceMotionEnabled }

  private var displayCornerRadius: CGFloat {
    guard let window = card.window else { return 0 }
    return DrawerCorner.displayRadius(
      screen: window.screen.bounds.size,
      hasHomeIndicator: window.safeAreaInsets.bottom > 0,
      idiom: card.traitCollection.userInterfaceIdiom
    )
  }

  private var hasActiveCardChrome: Bool {
    cardScrim.superview != nil
      || cardScrim.alpha > 0
      || pages.contains { page in
        page.container.layer.shadowOpacity > 0
          || page.container.layer.shadowPath != nil
          || page.host.view.layer.cornerRadius > 0
          || page.host.view.clipsToBounds
      }
  }
  /// For a dead drag's log: flags and the back pan's state only.
  var stateSummary: String {
    "depth=\(pages.count) popping=\(isPopping) offset=\(Int(offset)) landing=\(landing != nil) popped=\(poppedIDs.count) backPan=\(TouchProbeFormat.stateName(pan.state)) rootHidden=\(root.isHidden) rootInteractive=\(root.isUserInteractionEnabled)"
  }

  init(owner: UIViewController, card: UIView, root: UIView, ceiling: UIView) {
    self.owner = owner
    self.card = card
    self.root = root
    self.ceiling = ceiling
    super.init()
    _ = touchRecovery
    _ = backPanRecovery
    dim.backgroundColor = DrawerDim.color
    dim.alpha = 0
    dim.isUserInteractionEnabled = false
    dim.isAccessibilityElement = false
    cardScrim.backgroundColor = DrawerScrim.color
    cardScrim.alpha = 0
    cardScrim.isUserInteractionEnabled = false
    cardScrim.isAccessibilityElement = false
    cardScrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    _ = card.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (_: UIView, _) in
      guard let self, self.dim.superview != nil else { return }
      self.layoutPages()
    }
    card.addGestureRecognizer(pan)
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(sceneDidLeaveActive(_:)), name: UIScene.willDeactivateNotification, object: nil)
    center.addObserver(self, selector: #selector(sceneDidLeaveActive(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
    center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
  }

  @objc private func sceneDidLeaveActive(_ notification: Notification) {
    guard notification.object as? UIScene === card.window?.windowScene else { return }
    finishTransition()
  }

  @objc private func sceneDidActivate(_ notification: Notification) {
    guard notification.object as? UIScene === card.window?.windowScene else { return }
    if TranscriptTouchSafety.isStranded(pan) {
      pan.isEnabled = false
      pan.isEnabled = true
    }
    if stuckTransitionFault != nil {
      finishTransition()
    }
  }

  /// Matches the pages to `items`, bottom first: new ones push (the last
  /// with the push motion), missing ones pop (the top with the pop motion),
  /// and pages that stay take their new view.
  func update(_ items: [SessionStackPage]) {
    poppedIDs.formIntersection(items.map(\.id))
    let wanted = items.filter { !poppedIDs.contains($0.id) }
    var common = 0
    while common < pages.count, common < wanted.count, pages[common].id == wanted[common].id {
      pages[common].host.rootView = wanted[common].view
      pages[common].yieldsBackSwipe = wanted[common].yieldsBackSwipe
      common += 1
    }
    let leaving = Array(pages[common...])
    let arriving = Array(wanted[common...])
    guard !leaving.isEmpty || !arriving.isEmpty else { return }
    // The top is already animating out: an update meanwhile (the call
    // retargeting, a streamed batch) lets it finish rather than snapping it off.
    if isPopping, arriving.isEmpty, leaving.count == 1, leaving[0] === pages.last { return }
    let animated = owner.view.window != nil
    if arriving.isEmpty {
      pop(to: common, animated: animated)
      return
    }
    // A replacement (rare: the stack changed under a transition) lands at once
    // without firing the superseded pop's stale `onPopped` callback.
    finishTransition(suppressPopCallback: true)
    // A pop landing just now has taken its page off already.
    for page in leaving where pages.contains(where: { $0 === page }) { remove(page) }
    pages.removeAll { page in leaving.contains { $0 === page } }
    for (index, item) in arriving.enumerated() {
      push(item, animated: animated && index == arriving.count - 1)
    }
  }

  /// VoiceOver's escape and the back button go back one level.
  @discardableResult
  func popTop() -> Bool {
    guard canGoBack, !isPopping else { return false }
    let id = pages[pages.count - 1].id
    poppedIDs.insert(id)
    pop(to: pages.count - 1, animated: true) { [weak self] in self?.onPopped(self?.pages.count ?? 0) }
    return true
  }

  private func push(_ item: SessionStackPage, animated: Bool) {
    supersedeDrag()
    let container = UIView(frame: card.bounds)
    container.backgroundColor = .clear
    container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    // Shadow stays on the unclipped wrapper so clipping the hosted surface to
    // `DrawerCorner` while moving never cuts the shadow off.
    container.layer.shadowColor = UIColor.black.cgColor
    container.layer.shadowRadius = Self.shadowRadius
    container.layer.shadowOffset = .zero

    let host = UIHostingController(rootView: item.view)
    host.view.backgroundColor = ThemePalette.uiCanvas
    host.view.insetsLayoutMarginsFromSafeArea = false
    host.view.frame = container.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.view.layer.cornerCurve = .continuous

    owner.addChild(host)
    container.addSubview(host.view)
    card.insertSubview(container, belowSubview: ceiling)
    host.didMove(toParent: owner)
    // The parent gives up the keyboard, as a navigation push does.
    topView.endEditing(true)
    pages.append(Page(id: item.id, container: container, host: host, yieldsBackSwipe: item.yieldsBackSwipe))
    topChanged = true
    onTopChanged()
    let width = card.bounds.width
    guard animated, width > 0 else {
      offset = 0
      layoutPages()
      settleAtRest()
      return
    }
    if prefersReducedMotion {
      offset = 0
      layoutPages()
      container.alpha = 0
      let generation = beginTransition { [weak self] in self?.settleAtRest() }
      Motion.reduced.animate(reduceMotion: true, animations: { container.alpha = 1 }, completion: { [weak self] _ in
        self?.land(generation)
      })
      return
    }
    offset = width
    revealBeneath()
    animate(to: 0) { [weak self] in self?.settleAtRest() }
  }

  /// Takes pages off until `depth` remain; only the top one animates.
  private func pop(to depth: Int, animated: Bool, completion: @escaping () -> Void = {}) {
    // Supersedes any active drag and lands a transition still running, so the count below is what stays.
    finishTransition()
    guard pages.count > depth else { return completion() }
    // Pages below the top that are going too leave at once.
    while pages.count > depth + 1 {
      remove(pages.remove(at: pages.count - 2))
    }
    let top = pages[pages.count - 1]
    let width = card.bounds.width
    let finish = takeOff(top, then: completion)
    guard animated, width > 0 else { return finish() }
    isPopping = true
    revealBeneath()
    if prefersReducedMotion {
      let generation = beginTransition(landing: finish)
      Motion.reduced.animate(reduceMotion: true, animations: { top.container.alpha = 0 }, completion: { [weak self] _ in
        self?.land(generation)
      })
      return
    }
    animate(to: width, then: finish)
  }

  /// Removes `top` once it has left, and rests on the page beneath.
  private func takeOff(_ top: Page, then completion: @escaping () -> Void) -> () -> Void {
    { [weak self] in
      guard let self else { return }
      self.isPopping = false
      self.remove(top)
      self.pages.removeAll { $0 === top }
      self.offset = 0
      self.topChanged = true
      self.layoutPages()
      self.settleAtRest()
      self.onTopChanged()
      if !self.suppressPopCallback {
        completion()
      }
    }
  }

  /// Moves the top page toward `target` on the drawer's spring, then lands.
  private func animate(to target: CGFloat, velocity: CGFloat = 0, then land: @escaping () -> Void) {
    let width = card.bounds.width
    let generation = beginTransition(landing: land)
    spring.run(from: offset, to: target, velocity: velocity, bounds: 0...max(width, 0), step: { [weak self] in
      self?.offset = $0
      self?.layoutPages()
    }, settled: { [weak self] in
      self?.land(generation)
    })
  }

  /// Makes `landing` the running transition's; returns its generation.
  private func beginTransition(landing: @escaping () -> Void) -> Int {
    transitionGeneration += 1
    self.landing = landing
    return transitionGeneration
  }

  /// The transition `generation` finished: lands it, unless another has
  /// taken over or landed it since.
  private func land(_ generation: Int) {
    guard generation == transitionGeneration, let land = landing else { return }
    landing = nil
    land()
  }

  private func remove(_ page: Page) {
    if cardScrim.superview === page.host.view {
      cardScrim.alpha = 0
      cardScrim.removeFromSuperview()
    }
    page.host.willMove(toParent: nil)
    page.host.view.removeFromSuperview()
    page.container.removeFromSuperview()
    page.host.removeFromParent()
  }

  /// A drag in progress gives way to a push or pop the app makes.
  private func supersedeDrag() {
    isDragging = false
    guard pan.state == .began || pan.state == .changed else { return }
    dragSuperseded = true
    pan.isEnabled = false
    pan.isEnabled = true
  }

  /// Supersedes any active back drag, lands a transition still running where it
  /// was going, and settles any interrupted drag or stranded visual state to rest.
  func finishTransition(suppressPopCallback: Bool = false) {
    supersedeDrag()
    spring.stop()
    transitionGeneration += 1
    if let land = landing {
      landing = nil
      offset = 0
      let previous = self.suppressPopCallback
      self.suppressPopCallback = suppressPopCallback
      defer { self.suppressPopCallback = previous }
      land()
      return
    }
    if isPopping || offset != 0 || dim.superview != nil || hasActiveCardChrome || (pages.isEmpty && (root.isHidden || !root.transform.isIdentity || (isTopAccessible() && root.accessibilityElementsHidden))) {
      isPopping = false
      offset = 0
      layoutPages()
      settleAtRest()
    }
  }

  // MARK: The back pan

  @objc private func handlePan(_ pan: BackPanGestureRecognizer) {
    backPan(pan.state, translation: pan.fingerTranslation, velocity: pan.state == .ended ? pan.velocity(in: card).x : 0)
  }

  /// The back pan's events by value, so tests can drive them.
  func backPan(_ state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat = 0) {
    let width = card.bounds.width
    if dragSuperseded {
      if state == .began {
        dragSuperseded = false
      } else {
        if state != .changed { dragSuperseded = false }
        return
      }
    }
    guard width > 0, canGoBack else {
      if state == .ended || state == .cancelled || state == .failed {
        finishTransition()
      }
      return
    }
    // A finger already down as a pop began is recognized only now: the pop
    // owns the page until it lands, so this drag is ignored. Taking the page
    // would drop the pop's landing and leave it popping for good.
    if state == .began, isPopping {
      let depth = pages.count
      AppLog.app.info("page_stack_back_drag_ignored reason=popping depth=\(depth)")
      dragSuperseded = true
      return
    }
    switch state {
    case .began:
      // Caught mid-push: the drag takes the page from where it is.
      spring.stop()
      transitionGeneration += 1
      landing = nil
      isDragging = true
      dragStart = offset
      offset = min(max(dragStart + translation, 0), width)
      revealBeneath()
      topView.endEditing(true)
    case .changed:
      offset = min(max(dragStart + translation, 0), width)
      layoutPages()
    case .ended, .cancelled, .failed:
      isDragging = false
      let goesBack = state == .ended && MotionRelease.shouldCommit(translation: offset, velocity: velocity, distance: width)
      if goesBack, let top = pages.last {
        poppedIDs.insert(top.id)
        let finish = takeOff(top) { [weak self] in self?.onPopped(self?.pages.count ?? 0) }
        guard !prefersReducedMotion else { return finish() }
        isPopping = true
        animate(to: width, velocity: velocity, then: finish)
      } else {
        guard !prefersReducedMotion, offset > 0 || velocity > 0 else {
          offset = 0
          layoutPages()
          return settleAtRest()
        }
        animate(to: 0, velocity: velocity) { [weak self] in self?.settleAtRest() }
      }
    default:
      break
    }
  }

  // MARK: Layout

  /// The screen beneath the top shows (for a push, pop, or drag back).
  private func revealBeneath() {
    let views = allViews
    guard views.count > 1 else { return }
    let beneath = views[views.count - 2]
    beneath.isHidden = false
    beneath.accessibilityElementsHidden = true
    if dim.frame != card.bounds {
      dim.frame = card.bounds
    }
    if dim.superview !== card {
      dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    card.insertSubview(dim, aboveSubview: beneath)
    layoutPages()
  }

  /// The top page at `offset`, rounded to `DrawerCorner` with a matching
  /// shadow path and `DrawerScrim.color` overlay (`alpha = progress`) while
  /// moving; the page beneath parallaxes and darkens under `DrawerDim`.
  private func layoutPages() {
    let views = allViews
    let width = max(card.bounds.width, 1)
    let progress = min(max(offset / width, 0), 1)
    let reduced = prefersReducedMotion
    let active = !pages.isEmpty && !reduced && (isPageMoving || offset > 0)
    let radius = active ? DrawerCorner.radius(isMoving: isPageMoving, offset: offset, display: displayCornerRadius) : 0
    for (index, view) in views.enumerated() {
      if index == views.count - 1 {
        view.transform = CGAffineTransform(translationX: offset, y: 0)
      } else if index == views.count - 2 {
        view.transform = CGAffineTransform(translationX: reduced ? 0 : -width * Self.parallax * (1 - progress), y: 0)
      } else {
        view.transform = .identity
      }
    }
    for (index, page) in pages.enumerated() {
      if index == pages.count - 1, active {
        applyCardChrome(
          page,
          radius: radius,
          shadowOpacity: Self.shadowOpacity * Float(1 - progress),
          scrimAlpha: progress
        )
      } else {
        clearCardChrome(page)
      }
    }
    if !active {
      cardScrim.alpha = 0
      cardScrim.removeFromSuperview()
    }
    dim.alpha = reduced ? 0 : DrawerDim.alpha(progress: progress, maximum: DrawerDim.maximum(for: card.traitCollection))
  }

  private func applyCardChrome(_ page: Page, radius: CGFloat, shadowOpacity: Float, scrimAlpha: CGFloat) {
    guard let surface = page.host.view else { return }
    if surface.layer.cornerRadius != radius {
      surface.layer.cornerRadius = radius
    }
    let clips = radius > 0
    if surface.clipsToBounds != clips {
      surface.clipsToBounds = clips
    }
    if cardScrim.frame != surface.bounds {
      cardScrim.frame = surface.bounds
    }
    if cardScrim.superview !== surface {
      surface.addSubview(cardScrim)
    } else if surface.subviews.last !== cardScrim {
      surface.bringSubviewToFront(cardScrim)
    }
    if cardScrim.alpha != scrimAlpha {
      cardScrim.alpha = scrimAlpha
    }
    let shadowLayer = page.container.layer
    if shadowLayer.shadowOpacity != shadowOpacity {
      shadowLayer.shadowOpacity = shadowOpacity
    }
    let bounds = page.container.bounds
    if !bounds.isEmpty, page.shadowBounds != bounds || page.shadowCornerRadius != radius || shadowLayer.shadowPath == nil {
      shadowLayer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
      page.shadowBounds = bounds
      page.shadowCornerRadius = radius
    }
  }

  private func clearCardChrome(_ page: Page) {
    guard let surface = page.host.view else { return }
    if surface.layer.cornerRadius != 0 {
      surface.layer.cornerRadius = 0
    }
    if surface.clipsToBounds {
      surface.clipsToBounds = false
    }
    if cardScrim.superview === surface {
      cardScrim.alpha = 0
      cardScrim.removeFromSuperview()
    }
    let shadowLayer = page.container.layer
    if shadowLayer.shadowOpacity != 0 {
      shadowLayer.shadowOpacity = 0
    }
    if shadowLayer.shadowPath != nil {
      shadowLayer.shadowPath = nil
    }
    page.shadowBounds = nil
    page.shadowCornerRadius = nil
  }

  /// At rest: only the top screen shows, takes touches, and reaches
  /// VoiceOver; clipping, rounded corners, shadow, card scrim, and parent dim
  /// all clear so full-screen scrolling pays no offscreen clip cost.
  private func settleAtRest() {
    isDragging = false
    let accessible = isTopAccessible()
    let views = allViews
    for (index, view) in views.enumerated() {
      let isTop = index == views.count - 1
      view.isHidden = !isTop
      view.alpha = 1
      view.accessibilityElementsHidden = !(isTop && accessible)
      view.transform = .identity
    }
    for page in pages {
      clearCardChrome(page)
    }
    cardScrim.alpha = 0
    cardScrim.removeFromSuperview()
    dim.alpha = 0
    dim.removeFromSuperview()
    if topChanged {
      topChanged = false
      if accessible {
        UIAccessibility.post(notification: .screenChanged, argument: nil)
      }
    }
  }
}
