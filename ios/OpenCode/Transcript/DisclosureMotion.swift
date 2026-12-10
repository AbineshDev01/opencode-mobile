import SwiftUI

/// A row opening or closing on its own critically damped `TunableSpring` pair
/// (`TranscriptTunables.disclosureOpen` / `TranscriptTunables.disclosureClose`),
/// snappier than shared `Motion.layout` / `Motion.collapse` so disclosures can
/// be tuned independently without shifting other layout transitions.
/// The disclosure's one curve, shared across SwiftUI row transitions, UIKit's
/// edge mask animation, and bands that draw themselves with the row's edge
/// (`BandMotion`).
enum DisclosureMotion {
  /// The tunable spring for opening or closing an inline transcript disclosure.
  static func tunableSpring(opening: Bool) -> TunableSpring {
    opening ? TranscriptTunables.disclosureOpen : TranscriptTunables.disclosureClose
  }

  /// Closing is quicker than opening.
  static func duration(opening: Bool) -> TimeInterval {
    tunableSpring(opening: opening).duration.value
  }

  /// Critically damped (`0.0`) by default so nothing overshoots and settles back.
  static func bounce(opening: Bool) -> Double {
    tunableSpring(opening: opening).bounce.value
  }

  /// SwiftUI's half (rows moving inside the cell) on the same curve.
  static func animation(opening: Bool) -> Animation {
    tunableSpring(opening: opening).animation(reduceMotion: false)
  }

  /// UIKit's half (the row's edge mask and rows below) on the same curve.
  @MainActor static func animate(
    opening: Bool,
    animations: @escaping () -> Void,
    completion: ((Bool) -> Void)? = nil
  ) {
    tunableSpring(opening: opening).animate(reduceMotion: false, animations: animations, completion: completion)
  }
}
