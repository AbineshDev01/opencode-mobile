import SwiftUI
import UIKit

/// The Resonance onboarding's shared parts (spec: `resonance-tools/style.css`):
/// the design's type scale, its SVG glyphs, and the controls and layout its
/// pages draw with. CSS px are points; every colour comes from the page's
/// `ResonancePalette`, never from the environment's colour scheme.
nonisolated struct ResonanceTextStyle: Equatable, Sendable {
  var size: CGFloat
  /// The CSS line box (`line-height`), nil where the design sets none.
  var lineHeight: CGFloat?
  /// The CSS `font-weight`, 400 … 700.
  var weight: CGFloat
  /// The CSS `letter-spacing`, in points at the design size.
  var tracking: CGFloat
  /// `--mono` (SF Mono) rather than `--sans` (SF Pro).
  var mono: Bool
  /// The Dynamic Type size the design's own size scales from.
  var textStyle: Font.TextStyle

  /// `.title`, `.t2`: 25 / 31 / 650 / -0.75 (-0.72 here: SF's advances run 0.03 pt narrower than the browser's at this weight).
  static let title = ResonanceTextStyle(size: 25, lineHeight: 31, weight: 650, tracking: -0.72, mono: false, textStyle: .title2)
  /// `.screen` text, `.steps li`, `.hint`: 15 / 22 / 400 / -0.15.
  static let body = ResonanceTextStyle(size: 15, lineHeight: 22, weight: 400, tracking: -0.15, mono: false, textStyle: .body)
  /// `.sub`: 15 / 21 / 400 / -0.15.
  static let sub = ResonanceTextStyle(size: 15, lineHeight: 21, weight: 400, tracking: -0.15, mono: false, textStyle: .body)
  /// `.host`: SF Mono 12.5 / 18 / 500 / 0.
  static let host = ResonanceTextStyle(size: 12.5, lineHeight: 18, weight: 500, tracking: 0, mono: true, textStyle: .footnote)
  /// `.steps li > b`: SF Mono 11.5 / 22 / 500 / -0.15.
  static let stepNumber = ResonanceTextStyle(size: 11.5, lineHeight: 22, weight: 500, tracking: -0.15, mono: true, textStyle: .footnote)
  /// `.steps strong`: 15 / 22 / 600 / -0.15.
  static let strong = ResonanceTextStyle(size: 15, lineHeight: 22, weight: 600, tracking: -0.15, mono: false, textStyle: .body)
  /// `.seg button`: 13 / 28 / 500 / -0.078.
  static let segment = ResonanceTextStyle(size: 13, lineHeight: 28, weight: 500, tracking: -0.078, mono: false, textStyle: .subheadline)
  /// The selected `.seg button`: 13 / 28 / 600 / -0.078.
  static let segmentSelected = ResonanceTextStyle(size: 13, lineHeight: 28, weight: 600, tracking: -0.078, mono: false, textStyle: .subheadline)
  /// `.cmd`: SF Mono 12.5 / 1 / 500 / 0.
  static let command = ResonanceTextStyle(size: 12.5, lineHeight: nil, weight: 500, tracking: 0, mono: true, textStyle: .footnote)
  /// `.cta`: 16 / normal / 600 / -0.224.
  static let cta = ResonanceTextStyle(size: 16, lineHeight: nil, weight: 600, tracking: -0.224, mono: false, textStyle: .headline)
  /// `.quiet`: 14.5 / normal / 500 / -0.116 (-0.21 here: SF's advances run 0.1 pt wider than the browser's at this size).
  static let quiet = ResonanceTextStyle(size: 14.5, lineHeight: nil, weight: 500, tracking: -0.21, mono: false, textStyle: .headline)
  /// `.nav b`: 16 / normal / 600 / -0.224.
  static let navTitle = ResonanceTextStyle(size: 16, lineHeight: nil, weight: 600, tracking: -0.224, mono: false, textStyle: .headline)
  /// `.navbtn`: 15 / normal / 500 / -0.15.
  static let navButton = ResonanceTextStyle(size: 15, lineHeight: nil, weight: 500, tracking: -0.15, mono: false, textStyle: .body)
  /// `.pill`: 15 / normal / 500 / -0.15.
  static let pill = ResonanceTextStyle(size: 15, lineHeight: nil, weight: 500, tracking: -0.15, mono: false, textStyle: .body)
  /// `.textbtn`: 16 / normal / 400 / -0.224.
  static let sheetButton = ResonanceTextStyle(size: 16, lineHeight: nil, weight: 400, tracking: -0.224, mono: false, textStyle: .headline)
  /// `.ghead`: 12.5 / normal / 500 / +0.125.
  static let groupHead = ResonanceTextStyle(size: 12.5, lineHeight: nil, weight: 500, tracking: 0.125, mono: false, textStyle: .footnote)
  /// `.lrow input`: 15 / normal / 400 / -0.15.
  static let field = ResonanceTextStyle(size: 15, lineHeight: nil, weight: 400, tracking: -0.15, mono: false, textStyle: .body)
  /// `.linkgrp .lrow input`: SF Mono 13.5 / normal / 400 / -0.2025.
  static let fieldMono = ResonanceTextStyle(size: 13.5, lineHeight: nil, weight: 400, tracking: -0.2025, mono: true, textStyle: .body)
  /// `.pastebtn`: 13 / normal / 500 / -0.13.
  static let pasteButton = ResonanceTextStyle(size: 13, lineHeight: nil, weight: 500, tracking: -0.13, mono: false, textStyle: .subheadline)
  /// `.ghint`: 12.5 / 17.5 / 400 / -0.0625.
  static let groupHint = ResonanceTextStyle(size: 12.5, lineHeight: 17.5, weight: 400, tracking: -0.0625, mono: false, textStyle: .footnote)
  /// `.alert h3`: 17 / 22 / 600 / -0.374.
  static let alertTitle = ResonanceTextStyle(size: 17, lineHeight: 22, weight: 600, tracking: -0.374, mono: false, textStyle: .headline)
  /// `.alert p`: 14.5 / 20 / 400 / -0.145.
  static let alertBody = ResonanceTextStyle(size: 14.5, lineHeight: 20, weight: 400, tracking: -0.145, mono: false, textStyle: .subheadline)
  /// `.alert button`: 16 / normal / 500 / -0.224.
  static let alertButton = ResonanceTextStyle(size: 16, lineHeight: nil, weight: 500, tracking: -0.224, mono: false, textStyle: .headline)
  /// `.alert .pri`: 16 / normal / 600 / -0.224.
  static let alertPrimary = ResonanceTextStyle(size: 16, lineHeight: nil, weight: 600, tracking: -0.224, mono: false, textStyle: .headline)

  /// The design's size at `.large`, scaled for `size`'s Dynamic Type.
  func font(_ size: DynamicTypeSize) -> Font {
    Font(uiFont(size))
  }

  fileprivate func uiFont(_ size: DynamicTypeSize) -> UIFont {
    let pointSize = scaled(self.size, size)
    let uiWeight = Self.uiWeight(weight)
    return mono
      ? UIFont.monospacedSystemFont(ofSize: pointSize, weight: uiWeight)
      : UIFont.systemFont(ofSize: pointSize, weight: uiWeight)
  }

  /// A design length scaled with this style's Dynamic Type text style.
  fileprivate func scaled(_ value: CGFloat, _ size: DynamicTypeSize) -> CGFloat {
    UIFontMetrics(forTextStyle: uiTextStyle).scaledValue(
      for: value,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    )
  }

  fileprivate var uiTextStyle: UIFont.TextStyle {
    switch textStyle {
    case .largeTitle: .largeTitle
    case .title: .title1
    case .title2: .title2
    case .title3: .title3
    case .headline: .headline
    case .subheadline: .subheadline
    case .body: .body
    case .callout: .callout
    case .footnote: .footnote
    case .caption: .caption1
    case .caption2: .caption2
    default: .body
    }
  }

  /// CSS weights to `UIFont.Weight`: 400 → 0 (regular), 500 → 0.23 (medium),
  /// 600 → 0.3 (semibold), 700 → 0.4 (bold), linear in between.
  fileprivate static func uiWeight(_ css: CGFloat) -> UIFont.Weight {
    let css = min(max(css, 400), 700)
    let raw: CGFloat
    if css <= 500 {
      raw = (css - 400) / 100 * 0.23
    } else if css <= 600 {
      raw = 0.23 + (css - 500) / 100 * 0.07
    } else {
      raw = 0.3 + (css - 600) / 100 * 0.1
    }
    return UIFont.Weight(rawValue: raw)
  }
}

extension View {
  /// The style's font and tracking, and padding to its CSS line box, so a
  /// text's frame matches the design's (one line or many).
  func resonanceText(_ style: ResonanceTextStyle) -> some View {
    modifier(ResonanceTextModifier(style: style))
  }
}

private struct ResonanceTextModifier: ViewModifier {
  let style: ResonanceTextStyle
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  func body(content: Content) -> some View {
    let font = style.uiFont(dynamicTypeSize)
    // CSS adds half the leading above and below every line box; `lineSpacing`
    // only covers the gaps between lines, so the rest is padding.
    let leading = style.lineHeight.map { style.scaled($0, dynamicTypeSize) - font.lineHeight } ?? 0
    return content
      .font(Font(font))
      .tracking(style.tracking * font.pointSize / style.size)
      .lineSpacing(leading)
      .padding(.vertical, leading / 2)
  }
}

/// The design's SVG icons (`markup.html`), drawn in the current foreground style.
nonisolated enum ResonanceGlyph: Sendable {
  case scan, copy, check, clipboard

  /// The SVG's 20 pt viewBox.
  fileprivate static let box: CGFloat = 20

  /// The SVG's `stroke-width`, in that box.
  fileprivate var strokeWidth: CGFloat {
    switch self {
    case .scan: 1.7
    case .copy, .clipboard: 1.6
    case .check: 2
    }
  }

  fileprivate var hasFill: Bool {
    switch self {
    case .scan: true
    case .copy, .check, .clipboard: false
    }
  }

  /// The stroked outline, in the 20 pt viewBox.
  fileprivate var line: Path {
    switch self {
    case .scan: Self.scanLine
    case .copy: Self.copyLine
    case .check: Self.checkLine
    case .clipboard: Self.clipboardLine
    }
  }

  /// The filled shapes (the Scan Code icon's four modules), in the same viewBox.
  fileprivate var fill: Path? {
    switch self {
    case .scan: Self.scanFill
    case .copy, .check, .clipboard: nil
    }
  }

  /// The Scan Code brackets: `M2.6 6.6V5a2.4 2.4 0 0 1 2.4-2.4h1.6M13.4 2.6H15A2.4 2.4 0 0 1 17.4 5v1.6M17.4 13.4V15a2.4 2.4 0 0 1-2.4 2.4h-1.6M6.6 17.4H5A2.4 2.4 0 0 1 2.6 15v-1.6`.
  private static let scanLine: Path = {
    var path = Path()
    path.move(to: CGPoint(x: 2.6, y: 6.6))
    path.addLine(to: CGPoint(x: 2.6, y: 5))
    arc(&path, center: CGPoint(x: 5, y: 5), radius: 2.4, from: 180, to: 270)
    path.addLine(to: CGPoint(x: 6.6, y: 2.6))
    path.move(to: CGPoint(x: 13.4, y: 2.6))
    path.addLine(to: CGPoint(x: 15, y: 2.6))
    arc(&path, center: CGPoint(x: 15, y: 5), radius: 2.4, from: 270, to: 360)
    path.addLine(to: CGPoint(x: 17.4, y: 6.6))
    path.move(to: CGPoint(x: 17.4, y: 13.4))
    path.addLine(to: CGPoint(x: 17.4, y: 15))
    arc(&path, center: CGPoint(x: 15, y: 15), radius: 2.4, from: 0, to: 90)
    path.addLine(to: CGPoint(x: 13.4, y: 17.4))
    path.move(to: CGPoint(x: 6.6, y: 17.4))
    path.addLine(to: CGPoint(x: 5, y: 17.4))
    arc(&path, center: CGPoint(x: 5, y: 15), radius: 2.4, from: 90, to: 180)
    path.addLine(to: CGPoint(x: 2.6, y: 13.4))
    return path
  }()

  /// `rect x7.5 y7.5 w9.5 h9.5 rx2.6` and `M12.5 7.5V5.6A2.6 2.6 0 0 0 9.9 3H5.6A2.6 2.6 0 0 0 3 5.6v4.3a2.6 2.6 0 0 0 2.6 2.6h1.9`.
  private static let copyLine: Path = {
    var path = Path()
    path.addRoundedRect(in: CGRect(x: 7.5, y: 7.5, width: 9.5, height: 9.5), cornerSize: CGSize(width: 2.6, height: 2.6))
    path.move(to: CGPoint(x: 12.5, y: 7.5))
    path.addLine(to: CGPoint(x: 12.5, y: 5.6))
    arc(&path, center: CGPoint(x: 9.9, y: 5.6), radius: 2.6, from: 0, to: -90)
    path.addLine(to: CGPoint(x: 5.6, y: 3))
    arc(&path, center: CGPoint(x: 5.6, y: 5.6), radius: 2.6, from: 270, to: 180)
    path.addLine(to: CGPoint(x: 3, y: 9.9))
    arc(&path, center: CGPoint(x: 5.6, y: 9.9), radius: 2.6, from: 180, to: 90)
    path.addLine(to: CGPoint(x: 7.5, y: 12.5))
    return path
  }()

  /// `M4.5 10.6l3.6 3.6 7.4-8.2`.
  private static let checkLine: Path = {
    var path = Path()
    path.move(to: CGPoint(x: 4.5, y: 10.6))
    path.addLine(to: CGPoint(x: 8.1, y: 14.2))
    path.addLine(to: CGPoint(x: 15.5, y: 6))
    return path
  }()

  /// `rect x4.2 y4 w11.6 h13.4 rx2.6` and `M7.6 4v-.4A1.4 1.4 0 0 1 9 2.2h2a1.4 1.4 0 0 1 1.4 1.4V4`.
  private static let clipboardLine: Path = {
    var path = Path()
    path.addRoundedRect(in: CGRect(x: 4.2, y: 4, width: 11.6, height: 13.4), cornerSize: CGSize(width: 2.6, height: 2.6))
    path.move(to: CGPoint(x: 7.6, y: 4))
    path.addLine(to: CGPoint(x: 7.6, y: 3.6))
    arc(&path, center: CGPoint(x: 9, y: 3.6), radius: 1.4, from: 180, to: 270)
    path.addLine(to: CGPoint(x: 11, y: 2.2))
    arc(&path, center: CGPoint(x: 11, y: 3.6), radius: 1.4, from: 270, to: 360)
    path.addLine(to: CGPoint(x: 12.4, y: 4))
    return path
  }()

  /// The Scan Code icon's four filled `rect`s (rx .7, .7, .7, .4).
  private static let scanFill: Path = {
    let modules: [(x: CGFloat, y: CGFloat, side: CGFloat, radius: CGFloat)] = [
      (6.3, 6.3, 3, 0.7),
      (10.7, 6.3, 3, 0.7),
      (6.3, 10.7, 3, 0.7),
      (11.45, 11.45, 1.5, 0.4),
    ]
    var path = Path()
    for module in modules {
      path.addRoundedRect(
        in: CGRect(x: module.x, y: module.y, width: module.side, height: module.side),
        cornerSize: CGSize(width: module.radius, height: module.radius)
      )
    }
    return path
  }()

  /// A quarter circle from `from` to `to` degrees (y down), as the SVG arcs
  /// draw it, with the standard cubic approximation.
  private static func arc(_ path: inout Path, center: CGPoint, radius: CGFloat, from: CGFloat, to: CGFloat) {
    let handle = radius * 0.5523
    let a = from * .pi / 180
    let b = to * .pi / 180
    let start = CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a))
    let end = CGPoint(x: center.x + radius * cos(b), y: center.y + radius * sin(b))
    path.addCurve(
      to: end,
      control1: CGPoint(x: start.x - handle * sin(a), y: start.y + handle * cos(a)),
      control2: CGPoint(x: end.x + handle * sin(b), y: end.y - handle * cos(b))
    )
  }
}

struct ResonanceGlyphView: View {
  private let glyph: ResonanceGlyph
  private let size: CGFloat

  init(_ glyph: ResonanceGlyph, size: CGFloat) {
    self.glyph = glyph
    self.size = size
  }

  var body: some View {
    ZStack {
      ResonanceGlyphShape(glyph: glyph, filled: false)
        .stroke(style: StrokeStyle(lineWidth: glyph.strokeWidth * size / ResonanceGlyph.box, lineCap: .round, lineJoin: .round))
      if glyph.hasFill {
        ResonanceGlyphShape(glyph: glyph, filled: true)
          .fill()
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

nonisolated private struct ResonanceGlyphShape: Shape {
  let glyph: ResonanceGlyph
  let filled: Bool

  func path(in rect: CGRect) -> Path {
    let unit = min(rect.width, rect.height) / ResonanceGlyph.box
    let origin = CGPoint(
      x: rect.midX - ResonanceGlyph.box * unit / 2,
      y: rect.midY - ResonanceGlyph.box * unit / 2
    )
    let path = filled ? glyph.fill : glyph.line
    return path?.applying(CGAffineTransform(a: unit, b: 0, c: 0, d: unit, tx: origin.x, ty: origin.y)) ?? Path()
  }
}

/// `.seg`: the 172 × 32 track and its 84 pt thumb, in a 44 pt tap row.
struct ResonanceSegmentedControl: View {
  private let selection: ResonanceFeature.Mode
  private let palette: ResonancePalette
  private let onSelect: (ResonanceFeature.Mode) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(selection: ResonanceFeature.Mode, palette: ResonancePalette, onSelect: @escaping (ResonanceFeature.Mode) -> Void) {
    self.selection = selection
    self.palette = palette
    self.onSelect = onSelect
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      ZStack(alignment: .topLeading) {
        Capsule()
          .fill(palette.track)
        Capsule()
          .fill(palette.thumb)
          .frame(width: 84, height: 28)
          .overlay { Capsule().strokeBorder(thumbEdge, lineWidth: 0.5) }
          .shadow(color: thumbShadow, radius: thumbShadowRadius, y: thumbShadowY)
          .offset(x: 2 + (selection == .cli ? 84 : 0), y: 2)
      }
      .frame(width: 172, height: 32)
      .offset(y: 6)

      HStack(spacing: 0) {
        half(.desktop, "Desktop")
        half(.cli, "CLI")
      }
      .padding(.leading, 2)
    }
    .frame(width: 172, height: 44)
    .animation(ResonanceTunables.thumb.animation(reduceMotion: reduceMotion), value: selection)
    // Two choices in one group, the chosen one selected: VoiceOver reads it as
    // a segmented control would, with each half's frame its own.
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Where OpenCode runs")
  }

  private func half(_ mode: ResonanceFeature.Mode, _ title: String) -> some View {
    let isSelected = mode == selection
    return Button {
      onSelect(mode)
    } label: {
      Text(title)
        .resonanceText(isSelected ? .segmentSelected : .segment)
        .foregroundStyle(isSelected ? palette.fg : palette.fg2)
        // The 172 pt track holds its labels up to the largest standard size.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(width: 84, height: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  /// The palette names no appearance; its canvas does (black in the dark set,
  /// the page's near-white in the light), so `--thumb-sh`'s two shadows pick
  /// themselves.
  private var isDark: Bool {
    palette.canvas.resolve(in: EnvironmentValues()).linearRed < 0.5
  }

  private var thumbEdge: Color {
    isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
  }

  private var thumbShadow: Color {
    Color.black.opacity(isDark ? 0.3 : 0.1)
  }

  private var thumbShadowRadius: CGFloat {
    isDark ? 4 : 6
  }

  private var thumbShadowY: CGFloat {
    isDark ? 1 : 2
  }
}

/// `.cmd`: `$ opencode pair --remote` in a well, copying on tap.
struct ResonanceCommandButton: View {
  private let command: String
  private let palette: ResonancePalette
  private let onCopy: () -> Void

  @State private var copied = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(command: String, palette: ResonancePalette, onCopy: @escaping () -> Void) {
    self.command = command
    self.palette = palette
    self.onCopy = onCopy
  }

  var body: some View {
    Button {
      onCopy()
      withAnimation(ResonanceTunables.thumb.animation(reduceMotion: reduceMotion)) { copied = true }
      Task {
        try? await Task.sleep(for: .seconds(ResonanceTunables.copiedHold.value)) // motion-allow: sleep-visual-timer -- the Copied check's dwell
        withAnimation(ResonanceTunables.thumb.animation(reduceMotion: reduceMotion)) { copied = false }
      }
    } label: {
      HStack(spacing: 8) {
        Text("$")
          .foregroundStyle(palette.fg3)
        Text(command)
          .foregroundStyle(palette.fg)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        ZStack {
          ResonanceGlyphView(.copy, size: 15)
            .foregroundStyle(palette.fg3)
            .opacity(copied ? 0 : 1) // tap-target: ok a glyph inside the copy button's label
            .scaleEffect(copied ? 0.5 : 1)
          ResonanceGlyphView(.check, size: 15)
            .foregroundStyle(palette.fg)
            .opacity(copied ? 1 : 0) // tap-target: ok a glyph inside the copy button's label
            .scaleEffect(copied ? 1 : 0.5)
        }
        .frame(width: 15, height: 15)
      }
      .resonanceText(.command)
      .padding(.leading, 12)
      .padding(.trailing, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: 36)
      .background(palette.well, in: RoundedRectangle(cornerRadius: 10))
      .overlay {
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(palette.hair, lineWidth: 0.5)
      }
      .frame(height: 44)
      .contentShape(.rect)
    }
    .openCodePressStyle()
    .accessibilityLabel("Copy \(command)")
    .accessibilityValue(copied ? "Copied" : "")
  }
}

/// `.cta`: the page's primary capsule.
struct ResonancePrimaryButton: View {
  private let title: String
  private let glyph: ResonanceGlyph?
  private let palette: ResonancePalette
  private let isEnabled: Bool
  private let action: () -> Void

  init(
    _ title: String,
    glyph: ResonanceGlyph? = nil,
    palette: ResonancePalette,
    isEnabled: Bool = true,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.glyph = glyph
    self.palette = palette
    self.isEnabled = isEnabled
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        if let glyph {
          ResonanceGlyphView(glyph, size: 18)
            .offset(x: -2)
        }
        Text(title)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      .resonanceText(.cta)
      .foregroundStyle(palette.ctaForeground)
      .frame(maxWidth: .infinity)
      // The large glass style insets its label 15.1 pt (iOS 27.2); this makes the capsule the design's 50.
      .padding(.vertical, 0.35)
    }
    .openCodePrimaryButton()
    .tint(palette.ctaBackground)
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : 0.4)
  }
}

/// `.quiet`: a plain, full-width text button under the primary action.
struct ResonanceQuietButton: View {
  private let title: String
  private let palette: ResonancePalette
  private let action: () -> Void

  init(_ title: String, palette: ResonancePalette, action: @escaping () -> Void) {
    self.title = title
    self.palette = palette
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Text(title)
        .resonanceText(.quiet)
        .foregroundStyle(palette.fg2)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .openCodeTapTarget()
    }
    .openCodePressStyle()
  }
}

/// `.navbtn` (34 pt) and `.pill` (40 pt, with a glyph): a glass capsule whose
/// whole face takes the tap.
struct ResonanceGlassButton: View {
  private let title: String
  private let glyph: ResonanceGlyph?
  private let height: CGFloat
  private let palette: ResonancePalette
  private let action: () -> Void

  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  init(
    _ title: String,
    glyph: ResonanceGlyph? = nil,
    height: CGFloat,
    palette: ResonancePalette,
    action: @escaping () -> Void
  ) {
    self.title = title
    self.glyph = glyph
    self.height = height
    self.palette = palette
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Group {
        if reduceTransparency {
          face.background(palette.glass, in: Capsule())
        } else {
          face.openCodeGlass(in: .capsule, interactive: true)
        }
      }
      .openCodeTapTarget()
    }
    .buttonStyle(.plain)
  }

  private var face: some View {
    HStack(spacing: 7) {
      if let glyph {
        ResonanceGlyphView(glyph, size: 16)
      }
      Text(title)
        .resonanceText(height > 34 ? .pill : .navButton)
    }
    .foregroundStyle(palette.fg)
    .padding(.leading, glyph == nil ? 14 : 15)
    .padding(.trailing, glyph == nil ? 14 : 18)
    .frame(height: height)
  }
}

/// `.center`: a page's title, optional subtitle and optional host, centred in
/// the 32 pt side insets the design gives its text.
struct ResonanceMessage: View {
  private let title: String
  private let subtitle: AttributedString?
  private let host: String?
  private let palette: ResonancePalette

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  init(title: String, subtitle: AttributedString? = nil, host: String? = nil, palette: ResonancePalette) {
    self.title = title
    self.subtitle = subtitle
    self.host = host
    self.palette = palette
  }

  var body: some View {
    VStack(spacing: 0) {
      ResonanceBalancedLines {
        Text(title)
          .resonanceText(.title)
          .foregroundStyle(palette.fg)
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .accessibilityAddTraits(.isHeader)
      if let subtitle {
        ResonanceBalancedLines {
          Text(codeRuns(subtitle))
            .resonanceText(.sub)
            .foregroundStyle(palette.fg2)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
      }
      if let host {
        Text(host)
          .resonanceText(.host)
          .foregroundStyle(palette.fg3)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .padding(.top, 9)
      }
    }
    .padding(.horizontal, 32)
  }

  /// The subtitle's inline `code` spans in SF Mono, at the sub's size for this
  /// Dynamic Type.
  private func codeRuns(_ subtitle: AttributedString) -> AttributedString {
    let mono = ResonanceTextStyle.sub.font(dynamicTypeSize).monospaced()
    var text = AttributedString()
    for run in subtitle.runs {
      var piece = AttributedString(subtitle[run.range])
      if run.inlinePresentationIntent?.contains(.code) == true {
        piece.font = mono
      }
      text.append(piece)
    }
    return text
  }
}

/// A page under accessibility text sizes, where the design's absolute places
/// can't hold: its top row in the mark's band (`ResonanceGeometry.accessibleBand`),
/// its words scrolling under the band, and its actions below them at their
/// own height, in the page's 390 pt column. `reservesMark` false (the live
/// camera) gives the band up: the top row takes its own height.
struct ResonanceAccessibleFlow<Top: View, Content: View, Actions: View>: View {
  private let geometry: ResonanceGeometry
  private let reservesMark: Bool
  private let top: Top
  private let content: Content
  private let actions: Actions

  init(
    geometry: ResonanceGeometry,
    reservesMark: Bool = true,
    @ViewBuilder top: () -> Top,
    @ViewBuilder content: () -> Content,
    @ViewBuilder actions: () -> Actions
  ) {
    self.geometry = geometry
    self.reservesMark = reservesMark
    self.top = top()
    self.content = content()
    self.actions = actions()
  }

  var body: some View {
    VStack(spacing: 12) {
      // A stack, so an empty top row still holds the band.
      VStack(alignment: .leading, spacing: 0) { top }
        .frame(
          maxWidth: .infinity,
          minHeight: reservesMark ? ResonanceGeometry.accessibleBand - 12 : nil,
          alignment: .topLeading
        )
        .padding(.horizontal, 16)
        .padding(.top, geometry.top)
      ScrollView {
        content
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
      }
      .scrollBounceBehavior(.basedOnSize)
      VStack(spacing: 6) { actions }
        .padding(.horizontal, 24)
        .padding(.bottom, 28)
    }
    .frame(maxWidth: 390, maxHeight: .infinity)
    .frame(maxWidth: .infinity)
    .ignoresSafeArea()
  }
}

/// `text-wrap: balance`: wraps its text at the narrowest width that keeps the
/// lines it needs at the width offered, so they come out near equal, and
/// centres it. One line stays as it is.
struct ResonanceBalancedLines: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let text = subviews.first else { return .zero }
    let width = balancedWidth(text, proposal.width)
    let size = text.sizeThatFits(ProposedViewSize(width: width, height: nil))
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let text = subviews.first else { return }
    let width = balancedWidth(text, bounds.width)
    text.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: ProposedViewSize(width: width, height: nil))
  }

  /// Halves the gap between too narrow (more lines) and wide enough a few times: within a quarter point.
  private func balancedWidth(_ text: LayoutSubview, _ offered: CGFloat?) -> CGFloat? {
    guard let offered, offered.isFinite else { return offered }
    let height = text.sizeThatFits(ProposedViewSize(width: offered, height: nil)).height
    let single = text.sizeThatFits(.unspecified)
    guard single.width > offered else { return offered }
    var low = offered / 2, high = offered
    for _ in 0..<10 {
      let mid = (low + high) / 2
      if text.sizeThatFits(ProposedViewSize(width: mid, height: nil)).height > height + 0.5 { low = mid } else { high = mid }
    }
    return high
  }
}

/// `.actions`: the page's buttons, bottom-aligned 24 pt in from the sides.
struct ResonanceActions<Content: View>: View {
  private let bottom: CGFloat
  private let content: Content

  init(bottom: CGFloat, @ViewBuilder content: () -> Content) {
    self.bottom = bottom
    self.content = content()
  }

  var body: some View {
    VStack(spacing: 6) {
      content
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 24)
    .padding(.bottom, bottom)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
  }
}
