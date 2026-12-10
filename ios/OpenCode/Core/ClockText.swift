import Foundation

/// Compact `"m:ss"` / `"h:mm:ss"` clock strings for media badges and call timers.
nonisolated enum ClockText {
  static func duration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite else { return "0:00" }
    let total = max(0, Int(seconds.rounded()))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let rest = total % 60
    return hours > 0
      ? String(format: "%d:%02d:%02d", hours, minutes, rest)
      : String(format: "%d:%02d", minutes, rest)
  }

  static func minutesAndSeconds(_ totalSeconds: Int) -> String {
    let clamped = max(0, totalSeconds)
    return String(format: "%d:%02d", clamped / 60, clamped % 60)
  }
}
