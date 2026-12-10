import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// Compiled into both OpenCode and OpenCodeShare (no TCA or Dependencies):
// the composer's mic and the share sheet's are the same press.

/// Recognizes on touch-down: `.began` comes from `touchesBegan` itself,
/// with the touch's own timestamp, then `.changed` per move and `.ended` or
/// `.cancelled` once. Only the first finger counts; another one is ignored.
final class MicPressRecognizer: UIGestureRecognizer {
  /// When the finger landed and lifted, on the touch's clock (system uptime).
  private(set) var touchDownTime: TimeInterval = 0
  private(set) var touchUpTime: TimeInterval = 0
  /// The finger's travel since it landed, in window points.
  private(set) var translation: CGSize = .zero
  private var touch: UITouch?
  private var start: CGPoint = .zero

  override init(target: Any?, action: Selector?) {
    super.init(target: target, action: action)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard touch == nil, let first = touches.first else {
      for extra in touches where extra !== touch { ignore(extra, for: event) }
      return
    }
    touch = first
    touchDownTime = first.timestamp
    start = first.location(in: nil)
    translation = .zero
    state = .began
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    track(touch)
    state = .changed
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    track(touch)
    touchUpTime = touch.timestamp
    state = .ended
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let touch, touches.contains(touch) else { return }
    touchUpTime = touch.timestamp
    state = .cancelled
  }

  override func reset() {
    super.reset()
    touch = nil
  }

  private func track(_ touch: UITouch) {
    let location = touch.location(in: nil)
    translation = CGSize(width: location.x - start.x, height: location.y - start.y)
  }
}

/// What the mic's press reports, as `HoldToDictateButton` passes them on.
struct MicPressCallbacks {
  var onBegan: () -> Void
  var onDrag: (DictationDrag) -> Void
  var onArmed: (DictationArm?) -> Void
  var onReleased: () -> Void
  var onLocked: () -> Void
  /// The system took the touch, or the mic left the screen mid-press.
  var onInterrupted: () -> Void
  /// When the finger landed, on the touch's clock (system uptime), before
  /// `onBegan`: the app's press latency starts here (`DictationLatency`).
  var onTouchDown: (TimeInterval) -> Void = { _ in }
}

/// One press at a time, from touch-down to its end: tap, release, or
/// interruption, reported exactly once. A press still down when the mic's
/// view goes away (the composer swapping it out) ends as an interruption,
/// since UIKit then reports nothing more.
@MainActor
final class MicPress {
  var callbacks: MicPressCallbacks
  private var tracker = DictationHoldTracker()
  private(set) var isPressing = false

  init(callbacks: MicPressCallbacks) {
    self.callbacks = callbacks
  }

  isolated deinit {
    if isPressing { end(.interrupted) }
  }

  func began(at uptime: TimeInterval) {
    callbacks.onTouchDown(uptime)
    isPressing = true
    tracker = DictationHoldTracker()
    callbacks.onBegan()
  }

  func moved(_ translation: CGSize) {
    guard isPressing else { return }
    let wasArmed = tracker.armed
    tracker.update(translation)
    callbacks.onDrag(DictationDrag(translation: translation))
    if tracker.armed != wasArmed { callbacks.onArmed(tracker.armed) }
  }

  func ended(after duration: TimeInterval, cancelled: Bool) {
    guard isPressing else { return }
    end(tracker.ending(after: duration, cancelled: cancelled))
  }

  private func end(_ ending: DictationHoldTracker.Ending) {
    isPressing = false
    tracker = DictationHoldTracker()
    callbacks.onDrag(DictationDrag())
    switch ending {
    case .tap: callbacks.onLocked()
    case .release: callbacks.onReleased()
    case .interrupted: callbacks.onInterrupted()
    }
  }
}

/// The mic, Telegram style: touch and hold to record and let go to send.
/// Sliding up arms lock (keep recording hands-free) and sliding left arms
/// cancel; letting go commits whichever is armed. A quick tap locks. The
/// finger's travel goes to `onDrag` so the recording bar can follow it; this
/// view only owns the touch.
///
/// The touch is UIKit's (`MicPressRecognizer`), which begins in
/// `touchesBegan`, so recording starts the moment the finger lands whether
/// it turns out to be a tap or a hold: which one it was is decided at the
/// lift, from how long and how far it went. SwiftUI's gestures only reach a
/// held finger once the gesture system has settled who owns it.
struct HoldToDictateButton<Label: View>: View {
  /// Off while the recording is hands-free (see `MicPressGesture`).
  let isEnabled: Bool
  var onTouchDown: (TimeInterval) -> Void = { _ in }
  let onBegan: () -> Void
  let onDrag: (DictationDrag) -> Void
  let onArmed: (DictationArm?) -> Void
  let onReleased: () -> Void
  let onLocked: () -> Void
  /// The system cancelled the touch (Control Center, a call banner, a
  /// scroll view, the app leaving), or the mic left the screen mid-press.
  let onInterrupted: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    // A button that does nothing claims the mic's touches in SwiftUI's hit
    // testing, which otherwise hands a touch on the mic's right side to the
    // Send or Call button beside it, whose target reaches about 13 pt past
    // its frame (OC-471). The press itself stays the recognizer's.
    Button {} label: {
      label.gesture(
        MicPressGesture(
          isEnabled: isEnabled,
          callbacks: MicPressCallbacks(
            onBegan: onBegan, onDrag: onDrag, onArmed: onArmed,
            onReleased: onReleased, onLocked: onLocked, onInterrupted: onInterrupted,
            onTouchDown: onTouchDown
          )
        )
      )
    }
    .buttonStyle(ClaimsTouch())
  }
}

/// Draws the label as it is: no press highlight, no other look.
private struct ClaimsTouch: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { configuration.label }
}

struct MicPressGesture: UIGestureRecognizerRepresentable {
  /// Off while a recording is hands-free: the bar over the mic owns those
  /// touches, so none falls through to start another.
  let isEnabled: Bool
  let callbacks: MicPressCallbacks

  func makeCoordinator(converter: CoordinateSpaceConverter) -> MicPress {
    MicPress(callbacks: callbacks)
  }

  func makeUIGestureRecognizer(context: Context) -> MicPressRecognizer {
    let recognizer = MicPressRecognizer(target: nil, action: nil)
    recognizer.isEnabled = isEnabled
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: MicPressRecognizer, context: Context) {
    context.coordinator.callbacks = callbacks
    if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
  }

  func handleUIGestureRecognizerAction(_ recognizer: MicPressRecognizer, context: Context) {
    let press = context.coordinator
    switch recognizer.state {
    case .began:
      press.began(at: recognizer.touchDownTime)
    case .changed:
      press.moved(recognizer.translation)
    case .ended, .cancelled, .failed:
      press.ended(after: recognizer.touchUpTime - recognizer.touchDownTime, cancelled: recognizer.state != .ended)
    default:
      break
    }
  }
}
