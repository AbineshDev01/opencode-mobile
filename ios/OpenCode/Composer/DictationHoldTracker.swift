import CoreGraphics
import Foundation

// Compiled into both OpenCode and OpenCodeShare (no TCA, Dependencies or
// Tunables): the held mic's lock/cancel tracking and the geometry the
// dictation bar and its hold layer draw from, so the share sheet's mic moves
// exactly like the composer's.

/// What a held mic's slide has armed: up locks hands-free, left cancels.
enum DictationArm: Equatable, Sendable { case lock, cancel }

/// Where a held mic's finger has gone. Sliding up arms lock and sliding left
/// arms cancel. Every move measures progress toward both from where the
/// finger is now: its travel up over `lockDistance` and left over
/// `cancelDistance`. Nothing latches onto an axis, so one drag can swing
/// from cancel to lock and back. A target arms once its progress reaches 1
/// and leads the other's; it stays armed until the finger is `hysteresis`
/// short of its line or the other leads by `dominanceMargin`, so a finger
/// resting on a boundary never flickers.
struct DictationHoldTracker: Equatable {
  typealias Arm = DictationArm

  static let lockDistance: CGFloat = 56
  static let cancelDistance: CGFloat = 96
  static let hysteresis: CGFloat = 9
  /// How far an armed target's progress may trail the other's before it
  /// hands over.
  static let dominanceMargin: CGFloat = 0.15
  /// Shorter, stiller presses are taps.
  static let tapDuration: TimeInterval = 0.3
  static let tapSlop: CGFloat = 10

  /// Progress toward each target, 1 at its line.
  struct Progress: Equatable {
    var lock: CGFloat = 0
    var cancel: CGFloat = 0

    init(lock: CGFloat = 0, cancel: CGFloat = 0) {
      self.lock = lock
      self.cancel = cancel
    }

    init(_ translation: CGSize) {
      lock = max(0, -translation.height) / DictationHoldTracker.lockDistance
      cancel = max(0, -translation.width) / DictationHoldTracker.cancelDistance
    }
  }

  private(set) var armed: Arm?
  var progress = Progress()
  private(set) var maxDistance: CGFloat = 0

  mutating func update(_ translation: CGSize) {
    maxDistance = max(maxDistance, hypot(translation.width, translation.height))
    progress = Progress(translation)
    if let armed, holds(armed) { return }
    armed = [Arm.lock, .cancel].filter(arms).max { progress(of: $0) < progress(of: $1) }
  }

  private func progress(of arm: Arm) -> CGFloat {
    arm == .lock ? progress.lock : progress.cancel
  }

  private func distance(of arm: Arm) -> CGFloat {
    arm == .lock ? Self.lockDistance : Self.cancelDistance
  }

  private func other(_ arm: Arm) -> Arm { arm == .lock ? .cancel : .lock }

  /// Reached its line and leads.
  private func arms(_ arm: Arm) -> Bool {
    progress(of: arm) >= 1 && progress(of: arm) > progress(of: other(arm))
  }

  /// Still near enough its line and not overtaken.
  private func holds(_ arm: Arm) -> Bool {
    progress(of: arm) * distance(of: arm) >= distance(of: arm) - Self.hysteresis
      && progress(of: arm) + Self.dominanceMargin >= progress(of: other(arm))
  }

  /// How much each target's feedback shows for a finger at `translation`:
  /// all lock straight up, all cancel straight left, blended between 30°
  /// and 60° so a diagonal never switches the picture at once.
  static func weights(_ translation: CGSize) -> Progress {
    let up = max(0, -translation.height), left = max(0, -translation.width)
    guard up + left > 0 else { return Progress(lock: 0.5, cancel: 0.5) }
    let angle = atan2(up, left) * 180 / .pi
    let t = min(1, max(0, (angle - 30) / 30))
    let lock = t * t * (3 - 2 * t)
    return Progress(lock: lock, cancel: 1 - lock)
  }

  func isTap(after duration: TimeInterval) -> Bool {
    armed == nil && duration < Self.tapDuration && maxDistance < Self.tapSlop
  }

  enum Ending: Equatable {
    /// Short and still: locks hands-free.
    case tap
    /// Let go: sends, or commits what's armed.
    case release
    /// The system took the touch: never a send.
    case interrupted
  }

  func ending(after duration: TimeInterval, cancelled: Bool) -> Ending {
    if cancelled { return .interrupted }
    return isTap(after: duration) ? .tap : .release
  }
}

/// The finger's travel while holding the mic, for the bar to follow.
struct DictationDrag: Equatable {
  var translation: CGSize = .zero
}

/// Where the held mic's circle, lock target and scope sit, for the
/// composer's dictation bar (`DictationBarPose`) and the share sheet's.
enum DictationHoldGeometry {
  /// The circle under a sustained hold.
  static let holdDiameter: CGFloat = 68
  /// The lock target above it.
  static let targetDiameter: CGFloat = 38
  /// A bar control's slot.
  static let slot: CGFloat = 44

  /// Lock's feedback for a finger at `translation`: its progress, blended by direction.
  static func lockProgress(_ translation: CGSize) -> CGFloat {
    min(1, DictationHoldTracker.Progress(translation).lock) * DictationHoldTracker.weights(translation).lock
  }

  /// Cancel's feedback for a finger at `translation`.
  static func cancelProgress(_ translation: CGSize) -> CGFloat {
    min(1, DictationHoldTracker.Progress(translation).cancel) * DictationHoldTracker.weights(translation).cancel
  }

  /// How far the circle leans after the finger: toward lock or cancel as
  /// the direction blends between them, a few points either way near the
  /// start.
  static func follow(_ t: CGSize) -> CGSize {
    let weights = DictationHoldTracker.weights(t)
    let up = max(t.height * 0.3, -(DictationHoldTracker.lockDistance * 0.3 + 4))
    let left = max(t.width * 0.3, -(DictationHoldTracker.cancelDistance * 0.42 + 6))
    return CGSize(
      width: min(4, left < 0 ? left * weights.cancel : left),
      height: min(4, up < 0 ? up * weights.lock : up)
    )
  }

  /// The lock target, directly above the mic, where the finger goes to lock.
  static func lockCenter(aboveMic mic: CGPoint) -> CGPoint {
    CGPoint(x: mic.x, y: mic.y - holdDiameter / 2 - 30 - targetDiameter / 2)
  }

  /// The `chevron.up` between the circle and the lock target.
  static func lockChevronCenter(aboveMic mic: CGPoint, follow: CGSize) -> CGPoint {
    CGPoint(x: mic.x, y: mic.y - holdDiameter / 2 - 15 + follow.height * 0.5)
  }

  /// Where the scope starts, past the ×: further in while holding, where
  /// `chevron.left` sits.
  static func scopeLeadingInset(holding: Bool) -> Float {
    holding ? 84 : Float(6 + slot + 2)
  }

  /// Where the scope ends: before Stop and Send once locked; while holding,
  /// up to the circle, following it left. `spacing` is between Stop and Send.
  static func scopeTrailingInset(holding: Bool, micCenterX: CGFloat?, barWidth: CGFloat, follow: CGSize, spacing: CGFloat) -> Float {
    guard holding, let micCenterX, barWidth > 0 else { return Float(6 + slot * 2 + spacing + 2) }
    return Float(max(6, barWidth - micCenterX + 48 - min(0, follow.width)))
  }
}

/// The live input level, eased for the hold circle's swell: quick to rise,
/// slower to fall, never the raw per-buffer value.
final class DictationLevelFollower {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  private var value: Float = 0
  private var last: Date?

  func step(to target: Float, at date: Date) -> Float {
    let elapsed = Float(min(0.1, date.timeIntervalSince(last ?? date)))
    last = date
    let rate: Float = target > value ? 18 : 6
    value += (target - value) * min(1, elapsed * rate)
    return value
  }
}
