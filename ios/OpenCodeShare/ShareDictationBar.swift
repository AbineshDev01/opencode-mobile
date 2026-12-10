import SwiftUI

// The composer's dictation bar (`DictationScopeBar`, `DictationHoldLayer`,
// `DictationBarPresence` in OpenCode/Session/DictationViews.swift), drawn in
// the share sheet: the same tracker, geometry, `DotScopeView` and level
// follower, on the sheet's copy of the motion roles (`ShareMotion`). The app's
// views read `Motion`'s tunables and `SessionFeature`'s state, which this
// extension doesn't compile; keep the two in step.

/// The named space the mic, the bar, and its hold layer share.
let shareDictationSpace = "share-dictation-row"

/// What the bar draws of a recording, kept as it was while the bar fades
/// out (the controller is idle by then).
struct ShareDictationBarState: Equatable {
  var hold: ShareDictationController.Hold
  var phase: ShareDictationController.Phase
  var showsGuides: Bool
  var canSend: Bool
}

/// Where the recording is, for both halves of the bar (`DictationBarPose`).
struct ShareDictationPose: Equatable {
  var hold: ShareDictationController.Hold
  var phase: ShareDictationController.Phase
  var drag: DictationDrag
  var reducedMotion: Bool
  /// A sustained hold, not a tap: the circle has grown and the targets show.
  var showsGuides: Bool
  var isLeaving = false

  /// Between Stop and Send: the composer's mic and Send sit 2 pt apart, so
  /// Stop appears where the mic was and Send where Send was.
  static let spacing: CGFloat = 2

  var isLocked: Bool { hold.isLocked }
  /// Slid up and let go, rather than tapped.
  var lockedBySliding: Bool { isLocked && hold.armed == .lock }
  var isFinishing: Bool { phase.isFinishing }
  var isSending: Bool { phase.isFinishingToSend }
  var isHolding: Bool { !isLocked && !isFinishing && !isLeaving }
  /// Let go with nothing armed: the circle flies off with the message.
  var isSentFromHold: Bool { !isLocked && isSending }
  var cancelArmed: Bool { isHolding && hold.armed == .cancel }
  var lockArmed: Bool { isHolding && hold.armed == .lock }
  var guidesShown: Bool { isHolding && (showsGuides || hold.armed != nil) }
  var showsGrownCircle: Bool { showsGuides && !isLeaving }
  var lockProgress: CGFloat { isHolding ? DictationHoldGeometry.lockProgress(drag.translation) : 0 }
  var cancelProgress: CGFloat { isHolding ? DictationHoldGeometry.cancelProgress(drag.translation) : 0 }
  /// Still under Reduce Motion.
  var follow: CGSize {
    guard isHolding, !reducedMotion else { return .zero }
    return DictationHoldGeometry.follow(drag.translation)
  }
}

/// Recording takes the composer's row: Cancel · the warm-pearl scope ·
/// Stop (into the draft) · Send. While the mic is held only × and the scope
/// show, and `ShareDictationHoldLayer` draws the circle under the finger;
/// locked, Stop and Send fade and scale in where the mic and Send were.
struct ShareDictationScopeBar: View {
  let pose: ShareDictationPose
  /// The mic's centre, in `shareDictationSpace`.
  let micX: CGFloat?
  let canSend: Bool
  var isActive = true
  let onCancel: () -> Void
  let onStop: () -> Void
  let onSend: () -> Void

  @State private var lockedAt: Date?
  @State private var barFrame = CGRect.zero
  /// The × turns in from a + as the bar arrives, as the composer's does.
  @State private var arrived = false
  @ScaledMetric(relativeTo: .body) private var buttonDiameter: CGFloat = 34

  /// After a tap opens the bar, a quick second tap on the mic would land on
  /// Stop; the buttons ignore taps this long.
  private static let tapGuard: TimeInterval = 0.4
  private var slot: CGFloat { DictationHoldGeometry.slot }
  private var diameter: CGFloat { min(buttonDiameter, 44) }

  var body: some View {
    let p = pose
    HStack(spacing: 0) {
      cancelButton(p)
      Spacer(minLength: 0)

      Button { guarded(onStop) } label: {
        roundLabel(
          "stop.fill",
          font: .caption.weight(.bold),
          foreground: Color(.label),
          background: Color(.tertiarySystemFill),
          showsProgress: p.isFinishing && !p.isSending
        )
      }
      .buttonStyle(ShareMotion.PressStyle())
      .disabled(p.isFinishing)
      .modifier(ShareDictationLockedReveal(isLocked: p.isLocked, reducedMotion: p.reducedMotion))
      .accessibilityHidden(!p.isLocked || p.isLeaving)
      .accessibilityLabel(p.isFinishing && !p.isSending ? "Finishing dictation" : "Stop recording")
      .accessibilityHint("Puts the words in your message")
      .accessibilitySortPriority(2)

      Button { guarded(onSend) } label: {
        roundLabel(
          "arrow.up",
          font: .body.weight(.medium),
          foreground: canSend || p.isSending ? Color(.systemBackground) : Color(.tertiaryLabel),
          background: canSend || p.isSending ? Color(.label) : Color(.tertiarySystemFill),
          showsProgress: p.isSending
        )
      }
      .buttonStyle(ShareMotion.PressStyle())
      .disabled(p.isSending || !canSend)
      .modifier(ShareDictationLockedReveal(isLocked: p.isLocked, reducedMotion: p.reducedMotion))
      .padding(.leading, ShareDictationPose.spacing)
      .accessibilityHidden(!p.isLocked || p.isLeaving)
      .accessibilityLabel(p.isSending ? "Sending message" : "Send")
      .accessibilitySortPriority(1)
    }
    .frame(minHeight: 44)
    .overlay(alignment: .leading) {
      if p.guidesShown {
        Image(systemName: "chevron.left")
          .font(.caption.weight(.bold))
          .foregroundStyle(.secondary)
          .opacity(Double(1 - p.cancelProgress * 0.6))
          .offset(x: 50)
          .transition(.opacity)
          .accessibilityHidden(true)
      }
    }
    .background {
      // Locked, the bar owns every touch: a tap on the scope, or on a
      // disabled ×, ■ or ↑, never falls through to the field or mic beneath.
      Color.clear
        .contentShape(.rect)
        .onTapGesture {}
        .accessibilityHidden(true)
    }
    .background {
      DotScopeView(
        mode: .dictation(
          leadingInset: DictationHoldGeometry.scopeLeadingInset(holding: p.isHolding),
          trailingInset: DictationHoldGeometry.scopeTrailingInset(
            holding: p.isHolding, micCenterX: micX.flatMap { barFrame == .zero ? nil : $0 - barFrame.minX }, barWidth: barFrame.width, follow: p.follow,
            spacing: ShareDictationPose.spacing
          )
        ),
        isActive: isActive
      )
      .opacity(p.cancelArmed ? 0.28 : 1 - p.cancelProgress * 0.35)
      .padding(.horizontal, -6)
      .padding(.vertical, -6)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
    .accessibilityElement(children: .contain)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(shareDictationSpace)) } action: { barFrame = $0 }
    // While the finger is still down the mic underneath owns the touch, so
    // a hold or slide is never interrupted when this mounts.
    .allowsHitTesting(p.isLocked)
    .animation(ShareMotion.microIn(p.guidesShown ? .enter : .exit, reduceMotion: p.reducedMotion), value: p.guidesShown)
    .animation(ShareMotion.microIn(p.hold.armed != nil ? .enter : .exit, reduceMotion: p.reducedMotion), value: p.hold.armed)
    .onChange(of: p.isLocked, initial: true) { _, locked in
      if locked { lockedAt = .now }
    }
    // Locked again while the last bar was still fading out.
    .onChange(of: p.isLeaving) { wasLeaving, leaving in
      if wasLeaving, !leaving, p.isLocked { lockedAt = .now }
    }
    .onAppear {
      withAnimation(ShareMotion.microIn(.enter, reduceMotion: p.reducedMotion)) { arrived = true }
    }
  }

  private func guarded(_ action: () -> Void) {
    if !pose.lockedBySliding, let lockedAt, Date.now.timeIntervalSince(lockedAt) < Self.tapGuard { return }
    action()
  }

  /// The composer's + turned into the recording's ×, on its fill: red with
  /// a white × while sliding has armed cancel.
  private func cancelButton(_ p: ShareDictationPose) -> some View {
    Button(action: onCancel) {
      ZStack {
        Circle()
          .fill(p.cancelArmed ? Color.red : Color(.tertiarySystemFill))
          .frame(width: diameter, height: diameter)
          .scaleEffect(p.reducedMotion ? 1 : arrived ? (p.cancelArmed ? 1.1 : 1) : 0.6)
          .opacity(arrived ? 1 : 0) // tap-target: ok the × circle's arrival with the bar, whose button keeps its 44 pt frame
        Image(systemName: "plus")
          .font(.body.weight(.medium))
          .imageScale(.large)
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .rotationEffect(.degrees(arrived || p.reducedMotion ? 45 : 0))
          .scaleEffect(p.cancelArmed && !p.reducedMotion ? 1.1 : 1)
          .foregroundStyle(p.cancelArmed ? Color.white : Color.primary)
      }
      .frame(width: slot, height: slot)
      .contentShape(.rect)
      .animation(ShareMotion.microIn(p.cancelArmed ? .enter : .exit, reduceMotion: p.reducedMotion), value: p.cancelArmed)
    }
    .buttonStyle(ShareMotion.PressStyle())
    .disabled(p.isFinishing)
    .accessibilityHidden(p.isLeaving)
    .accessibilityLabel("Cancel dictation")
    .accessibilitySortPriority(3)
  }

  private func roundLabel(
    _ systemImage: String,
    font: Font,
    foreground: Color,
    background: Color,
    showsProgress: Bool
  ) -> some View {
    ZStack {
      Circle().fill(background)
      if showsProgress {
        SendingSpinner(stroke: foreground)
      } else {
        Image(systemName: systemImage)
          .font(font)
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .foregroundStyle(foreground)
      }
    }
    .frame(width: diameter, height: diameter)
    .frame(width: slot, height: slot)
    .contentShape(.rect)
  }
}

/// Stop and Send appear in their own places once a recording locks: plain
/// opacity and scale, so however the change is interrupted they settle
/// fully drawn. Under Reduce Motion they only fade.
private struct ShareDictationLockedReveal: ViewModifier {
  let isLocked: Bool
  let reducedMotion: Bool

  func body(content: Content) -> some View {
    content
      .scaleEffect(isLocked || reducedMotion ? 1 : 0.6)
      .opacity(isLocked ? 1 : 0) // tap-target: ok the dictation bar's lock reveal; hidden from VoiceOver until locked
      .animation(ShareMotion.microIn(isLocked ? .enter : .exit, reduceMotion: reducedMotion), value: isLocked)
  }
}

/// The parts of a held recording drawn above the composer's glass, so its
/// rim never crosses them: the circle that grows out of the mic under the
/// finger and the lock target above it. Purely visual; the mic owns the touch.
struct ShareDictationHoldLayer: View {
  let pose: ShareDictationPose
  /// The mic's centre: x in `shareDictationSpace`, y up from the capsule's
  /// bottom edge, where this layer's bottom sits.
  let micAnchor: CGPoint?
  var isActive = true

  /// Tall enough for the lock target above the mic.
  private static let canvasHeight: CGFloat = 400

  @State private var level = DictationLevelFollower()
  @Environment(\.dictationLevels) private var levels
  @ScaledMetric(relativeTo: .body) private var buttonDiameter: CGFloat = 34

  private var diameter: CGFloat { min(buttonDiameter, 44) }
  /// In the canvas, measured up from the capsule's bottom.
  private var micCenter: CGPoint {
    CGPoint(x: micAnchor?.x ?? 0, y: Self.canvasHeight - (micAnchor?.y ?? 0))
  }

  var body: some View {
    let p = pose
    ZStack(alignment: .topLeading) {
      Color.clear
      if p.guidesShown, micAnchor != nil {
        Image(systemName: "chevron.up")
          .font(.caption.weight(.bold))
          .foregroundStyle(.secondary)
          .opacity(Double(1 - p.lockProgress * 0.6))
          .accessibilityHidden(true)
          .position(DictationHoldGeometry.lockChevronCenter(aboveMic: micCenter, follow: p.follow))
          .transition(.opacity)
        lockTarget(p)
          .transition(.opacity)
      }
      if micAnchor != nil {
        circle(p)
      }
    }
    .frame(height: Self.canvasHeight)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .animation(ShareMotion.microIn(p.isLocked ? .exit : .enter, reduceMotion: p.reducedMotion), value: p.isLocked)
    .animation(ShareMotion.swap(.enter, reduceMotion: p.reducedMotion), value: p.phase)
    .animation(ShareMotion.microIn(p.guidesShown ? .enter : .exit, reduceMotion: p.reducedMotion), value: p.guidesShown)
    .animation(ShareMotion.microIn(p.hold.armed != nil ? .enter : .exit, reduceMotion: p.reducedMotion), value: p.hold.armed)
    // The circle trails the finger a few points (none under Reduce Motion).
    // motion-allow: bare-system-curve -- direct manipulation on the system's finger-follow spring, not a moment
    .animation(.interactiveSpring(duration: 0.18), value: p.drag)
  }

  /// The mic's size at first, swelling under a sustained hold with the
  /// voice. Locked, it fades out where it is; let go with nothing armed, it
  /// flies off with the message.
  private func circle(_ p: ShareDictationPose) -> some View {
    let shown = !p.isLocked && !p.isSentFromHold && !p.isLeaving
    let scale: CGFloat = p.reducedMotion || shown ? 1 : p.isSentFromHold ? 0.5 : 0.8
    return circleFace(p)
      .scaleEffect(scale)
      .offset(y: p.isSentFromHold && !p.reducedMotion ? -36 : 0)
      .opacity(shown ? 1 : 0) // tap-target: ok the hold circle is decoration following the finger, which already owns the touch
      .offset(p.follow)
      .position(micCenter)
  }

  private func circleFace(_ p: ShareDictationPose) -> some View {
    let grown = p.showsGrownCircle
    let swells = p.isHolding && p.showsGuides && !p.reducedMotion
    return TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !swells || !isActive)) { context in
      let swell = swells ? level.step(to: levels.level, at: context.date) : 0
      ZStack {
        Circle().fill(Color(.label))
        Image(systemName: "mic.fill")
          .font(grown ? .title2.weight(.semibold) : .body.weight(.medium))
          .dynamicTypeSize(...DynamicTypeSize.accessibility1)
          .foregroundStyle(Color(.systemBackground))
      }
      .frame(
        width: grown ? DictationHoldGeometry.holdDiameter : diameter,
        height: grown ? DictationHoldGeometry.holdDiameter : diameter
      )
      .scaleEffect(1 + CGFloat(swell) * 0.1)
    }
  }

  /// Glass above the mic while holding; filled when armed.
  private func lockTarget(_ p: ShareDictationPose) -> some View {
    ZStack {
      Circle().fill(.clear)
        .glassEffect(.regular, in: .circle)
      Circle().fill(p.lockArmed ? Color(.label) : Color(.tertiarySystemFill))
        .opacity(p.lockArmed ? 1 : 0) // tap-target: ok the lock target's armed fill, decoration inside its target
      Image(systemName: p.lockArmed ? "lock.fill" : "lock.open.fill")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(p.lockArmed ? Color(.systemBackground) : Color.secondary)
        .contentTransition(.symbolEffect(.replace))
    }
    .frame(width: DictationHoldGeometry.targetDiameter, height: DictationHoldGeometry.targetDiameter)
    .scaleEffect(p.lockArmed && !p.reducedMotion ? 1.1 : 1)
    .position(DictationHoldGeometry.lockCenter(aboveMic: micCenter))
  }
}

/// The bar and its hold layer fade in where they sit (`DictationBarTransition`),
/// arriving with the composer's fold.
struct ShareDictationBarTransition: Transition {
  let reducedMotion: Bool

  func body(content: Content, phase: TransitionPhase) -> some View {
    content
      .opacity(phase.isIdentity ? 1 : 0) // tap-target: ok a transition's fade: the bar is arriving or leaving
      .scaleEffect(phase.isIdentity || reducedMotion ? 1 : 0.98)
  }

  /// In with this transition; out by `ShareDictationBarPresence` first, so
  /// the removal itself is invisible.
  static func appearing(reducedMotion: Bool) -> AnyTransition {
    .asymmetric(
      insertion: AnyTransition(Self(reducedMotion: reducedMotion))
        .animation(ShareMotion.collapse(reduceMotion: reducedMotion)),
      removal: .identity
    )
  }
}

/// Leaving is state, not a removal transition (`DictationBarPresence`):
/// kept mounted, the bar fades out in place on `microOut`, and `onLeft`
/// takes it out of the tree once that fade has finished (its scope's
/// `MTKView` with it). Started again mid-fade, it comes back from where it is.
struct ShareDictationBarPresence: ViewModifier {
  let isLeaving: Bool
  let reducedMotion: Bool
  var onLeft: () -> Void = {}
  @State private var faded = false
  @State private var generation = 0

  func body(content: Content) -> some View {
    content
      .opacity(faded ? 0 : 1) // tap-target: ok the leaving bar stops taking touches below and leaves the tree when its fade ends
      .scaleEffect(faded ? ShareMotion.swapScale(reduceMotion: reducedMotion) : 1)
      .allowsHitTesting(!isLeaving)
      .accessibilityHidden(isLeaving)
      .onChange(of: isLeaving, initial: true) { _, leaving in fade(out: leaving) }
  }

  private func fade(out leaving: Bool) {
    guard leaving || faded else { return }
    generation &+= 1
    let token = generation
    withAnimation(ShareMotion.microIn(leaving ? .exit : .enter, reduceMotion: reducedMotion), completionCriteria: .removed) {
      faded = leaving
    } completion: {
      guard token == generation, leaving else { return }
      onLeft()
    }
  }
}
