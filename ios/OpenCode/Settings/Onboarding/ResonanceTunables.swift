import SwiftUI

/// The Resonance onboarding's values to judge on a phone (live from the Mac's
/// tune page while onboarding shows). Every spring here mirrors the design's
/// own (`opencode-mobile-resonance`, revision 4): its JS springs are mass 1
/// with stiffness k and damping c, so ω = √k and ζ = c / 2√k, which is
/// duration 2π/ω and bounce 1 − ζ in SwiftUI's terms.
nonisolated enum ResonanceTunables {
  // The scan, the landing and the copies.
  static let lockHold = Tunable<Double>("resonance.scan.lockHold", "Lock before pairing (s)", default: 0.42, in: 0...1.5, step: 0.02)
  /// Pairing shows at least this long, however fast the computer answers, so the lock reads.
  static let pairingMinimum = Tunable<Double>("resonance.pairing.minimum", "Pairing at least (s)", default: 2.4, in: 0...6, step: 0.1)
  static let connectedHold = Tunable<Double>("resonance.connected.hold", "Connected before the app (s)", default: 1.5, in: 0.4...5, step: 0.1)
  static let copiedHold = Tunable<Double>("resonance.copy.hold", "Copied check (s)", default: 1.6, in: 0.4...4, step: 0.1)
  static let pastedHold = Tunable<Double>("resonance.paste.hold", "Pasted label (s)", default: 1.4, in: 0.4...4, step: 0.1)
  /// How far the pairing field creeps toward the next step while it waits (0 … 1 of a step).
  static let progressCreep = Tunable<Double>("resonance.field.creep", "Pairing creep", default: 0.2, in: 0...0.5, step: 0.01)
  /// The deep link alert softens the field and the page as if out of focus (pt).
  static let deepLinkBlur = Tunable<Double>("resonance.alert.blur", "Alert background blur (pt)", default: 8, in: 0...16, step: 0.5)

  // Touch on the field.
  static let crossGap = Tunable<Double>("resonance.haptics.crossGap", "Grain gap (s)", default: 0.035, in: 0.01...0.2, step: 0.005)
  static let textureSpeed = Tunable<Double>("resonance.haptics.speed", "Texture full at (pt/s)", default: 900, in: 100...3000, step: 50)
}

nonisolated extension ResonanceTunables {
  /// `soft()` in the design (k 90, c 19): the mark, the mask, the theme and the overlays gliding.
  static let glide = TunableSpring("resonance.field.glide", "Field glide", duration: 0.66, bounce: 0)
  /// The state weights (k 120, c 16): idle, pairing, connected and error blending.
  static let blend = TunableSpring("resonance.field.blend", "State blend", duration: 0.57, bounce: 0.27)
  /// Pairing progress (k 60, c 15.5): how fast the computer's wave locks on.
  static let lock = TunableSpring("resonance.field.lock", "Pairing lock", duration: 0.81, bounce: 0)
  /// A finger pressing the glass (k 80, c 17).
  static let press = TunableSpring("resonance.field.press", "Finger press", duration: 0.70, bounce: 0.05)
  /// The segmented control's thumb (`--spring`, .55 s with overshoot).
  static let thumb = TunableSpring("resonance.segment.thumb", "Segment thumb", duration: 0.55, bounce: 0.22)
  /// A page arriving (`--ease`, .7 s transform, .45 s fade after .12 s).
  static let enter = TunableSpring("resonance.page.enter", "Page enter", duration: 0.7, bounce: 0)
  /// A page leaving (.5 s transform, .25 s fade).
  static let exit = TunableSpring("resonance.page.exit", "Page exit", duration: 0.4, bounce: 0)
  /// The steps swapping between Desktop and CLI (.55 s transform, .28 s fade and blur).
  static let steps = TunableSpring("resonance.steps.swap", "Steps swap", duration: 0.55, bounce: 0)
  /// The Add Server sheet rising (.62 s) and falling (.5 s).
  static let sheet = TunableSpring("resonance.sheet.open", "Sheet", duration: 0.62, bounce: 0)
  /// The deep link alert arriving (`--spring`, .5 s with overshoot).
  static let alert = TunableSpring("resonance.alert.open", "Alert", duration: 0.5, bounce: 0.2)

  /// Lists every knob up front: the field reads most of them only mid-frame.
  static func register() {
    let store = TuningStore.shared
    store.register(lockHold, pairingMinimum, connectedHold, copiedHold, pastedHold, progressCreep, deepLinkBlur, crossGap, textureSpeed)
    for spring in [glide, blend, lock, press, thumb, enter, exit, steps, sheet, alert] {
      store.register(spring)
    }
  }
}

extension TuningContext {
  static let resonance = TuningContext("resonance", label: "Onboarding")
}

/// The design's colours (`--canvas`, `--fg` …), one set per appearance, in sRGB.
nonisolated struct ResonancePalette: Equatable, Sendable {
  var canvas: Color
  var fg: Color
  var fg2: Color
  var fg3: Color
  var hair: Color
  var sep: Color
  var track: Color
  var thumb: Color
  var well: Color
  var ctaBackground: Color
  var ctaForeground: Color
  var sheet: Color
  var group: Color
  var scrim: Color
  /// The fallback fill of glass controls under Reduce Transparency.
  var glass: Color
  var ember: Color
  /// A hint that says what's wrong (`.ghint.err`).
  var problem: Color

  static func make(dark: Bool, increasedContrast: Bool = false) -> Self {
    let lift = increasedContrast
    if dark {
      return Self(
        canvas: .black,
        fg: Color(red: 0xf7 / 255, green: 0xf7 / 255, blue: 0xf8 / 255),
        fg2: Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255, opacity: lift ? 0.8 : 0.62),
        fg3: Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255, opacity: lift ? 0.6 : 0.34),
        hair: Color(white: 1, opacity: lift ? 0.3 : 0.14),
        sep: Color(white: 1, opacity: lift ? 0.2 : 0.08),
        track: Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255, opacity: 0.22),
        thumb: Color(white: 1, opacity: 0.15),
        well: Color(white: 1, opacity: 0.045),
        ctaBackground: .white,
        ctaForeground: Color(red: 0x0a / 255, green: 0x0a / 255, blue: 0x0c / 255),
        sheet: Color(red: 0x1c / 255, green: 0x1c / 255, blue: 0x1e / 255),
        group: Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255, opacity: 0.18),
        scrim: Color(white: 0, opacity: 0.5),
        glass: Color(red: 38 / 255, green: 38 / 255, blue: 41 / 255, opacity: 0.78),
        ember: Color(red: 0xee / 255, green: 0x6a / 255, blue: 0x40 / 255),
        problem: Color(red: 0xf5 / 255, green: 0x9e / 255, blue: 0x0b / 255)
      )
    }
    return Self(
      canvas: Color(red: 0xf6 / 255, green: 0xf6 / 255, blue: 0xf4 / 255),
      fg: Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x13 / 255),
      fg2: Color(red: 17 / 255, green: 17 / 255, blue: 19 / 255, opacity: lift ? 0.8 : 0.62),
      fg3: Color(red: 17 / 255, green: 17 / 255, blue: 19 / 255, opacity: lift ? 0.6 : 0.38),
      hair: Color(white: 0, opacity: lift ? 0.32 : 0.16),
      sep: Color(white: 0, opacity: lift ? 0.2 : 0.08),
      track: Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255, opacity: 0.14),
      thumb: .white,
      well: Color(white: 0, opacity: 0.035),
      ctaBackground: Color(red: 0x11 / 255, green: 0x11 / 255, blue: 0x13 / 255),
      ctaForeground: .white,
      sheet: Color(red: 0xf2 / 255, green: 0xf2 / 255, blue: 0xf4 / 255),
      group: .white,
      scrim: Color(white: 0, opacity: 0.22),
      glass: Color(red: 250 / 255, green: 250 / 255, blue: 250 / 255, opacity: 0.8),
      ember: Color(red: 0xbd / 255, green: 0x43 / 255, blue: 0x21 / 255),
      problem: Color(red: 0xf5 / 255, green: 0x9e / 255, blue: 0x0b / 255)
    )
  }

  /// Over the live camera: white text whatever the appearance (`[data-cam="on"]`).
  func overCamera(increasedContrast: Bool = false) -> Self {
    var palette = self
    palette.fg = .white
    palette.fg2 = Color(white: 1, opacity: increasedContrast ? 0.85 : 0.72)
    palette.fg3 = Color(white: 1, opacity: increasedContrast ? 0.65 : 0.44)
    palette.glass = Color(red: 60 / 255, green: 60 / 255, blue: 64 / 255, opacity: 0.55)
    return palette
  }
}

/// Where things sit. The design is one 390 × 844 pt screen with absolute
/// positions; on any other screen, everything from a page's text down keeps
/// its distance from the bottom, and the mark and its field scale between
/// the top edge and that text. At 390 × 844 this returns the design's numbers.
nonisolated struct ResonanceGeometry: Equatable, Sendable {
  /// The design's own height.
  static let designHeight: CGFloat = 844
  /// The design's top edge of the field (just under its 54 pt status bar).
  static let designTop: CGFloat = 58
  /// The OpenCode mark's module (`MU`): the mark is 4 × 5 of them.
  static let markUnit: CGFloat = 18

  var size: CGSize
  var safeTop: CGFloat

  /// Where the field may begin: under the status bar.
  var top: CGFloat { max(Self.designTop, safeTop + 4) }
  /// Bottom-anchored offset: a design y below the mark lands this much lower.
  var dy: CGFloat { size.height - Self.designHeight }

  /// A design y for text or controls: same distance from the bottom.
  func bottomAnchored(_ designY: CGFloat) -> CGFloat { designY + dy }

  /// One page's field placement in the design: the mark's centre y, the field's
  /// radius and edges, and the top of the text the field must clear.
  struct Placement: Equatable, Sendable {
    var markY: CGFloat
    var radius: CGFloat
    var maskTop: CGFloat
    var maskBottom: CGFloat
    var textTop: CGFloat
  }

  /// The field's design placement for each page (`VIEWS` in the design).
  static func design(_ page: ResonanceFieldPage) -> Placement {
    switch page {
    case .onboarding: Placement(markY: 262, radius: 262, maskTop: 58, maskBottom: 492, textTop: 491)
    case .scanLive: Placement(markY: 392, radius: 222, maskTop: 104, maskBottom: 720, textTop: 580)
    case .scanNoCamera: Placement(markY: 262, radius: 220, maskTop: 58, maskBottom: 446, textTop: 452)
    case .pairing: Placement(markY: 300, radius: 320, maskTop: 58, maskBottom: 566, textTop: 578)
    case .connected: Placement(markY: 312, radius: 330, maskTop: 58, maskBottom: 578, textTop: 590)
    case .failure: Placement(markY: 276, radius: 270, maskTop: 58, maskBottom: 516, textTop: 524)
    case .manual: Placement(markY: 206, radius: 188, maskTop: 58, maskBottom: 360, textTop: 372)
    }
  }

  /// Under accessibility text sizes the pages flow (`ResonanceAccessibleFlow`)
  /// and the mark keeps this band at the top to itself: the field fades out
  /// above the words.
  static let accessibleBand: CGFloat = 132

  /// The field's placement while the pages flow.
  var accessiblePlacement: Placement {
    Placement(
      markY: top + 64, radius: 160,
      maskTop: top, maskBottom: top + Self.accessibleBand, textTop: top + Self.accessibleBand
    )
  }

  /// The placement on this screen. `measuredTextTop` is where the page's text
  /// actually starts (larger Dynamic Type pushes it up); nil uses the design's,
  /// bottom-anchored.
  func placement(_ page: ResonanceFieldPage, measuredTextTop: CGFloat? = nil) -> Placement {
    let d = Self.design(page)
    let textTop = measuredTextTop ?? bottomAnchored(d.textTop)
    let span = max(1, d.textTop - Self.designTop)
    let scale = max(0.4, (textTop - top) / span)
    return Placement(
      markY: top + (d.markY - Self.designTop) * scale,
      radius: d.radius * min(1.15, scale),
      maskTop: top + (d.maskTop - Self.designTop),
      maskBottom: d.maskBottom + (textTop - d.textTop),
      textTop: textTop
    )
  }

  /// The mark's centre x: the screen's middle.
  var midX: CGFloat { size.width / 2 }
}

/// Which page's placement the field takes (the design's `VIEWS`, with the
/// scanner split by whether a camera feed shows).
nonisolated enum ResonanceFieldPage: Equatable, Sendable {
  case onboarding, scanLive, scanNoCamera, pairing, connected, failure, manual
}
