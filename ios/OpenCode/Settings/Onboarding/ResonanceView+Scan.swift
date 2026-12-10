import SwiftUI

/// The finder's measurements, in the design's points (the `.finder` rule and
/// its corner boxes).
nonisolated private enum ResonanceFinderMetrics {
  static let side: CGFloat = 248
  static let radius: CGFloat = 30
  /// The corner brackets: a 34 pt box with 2.5 pt borders.
  static let corner: CGFloat = 34
  static let stroke: CGFloat = 2.5
  /// How far the dim reaches past the hole, so the lock's scale still covers
  /// the screen (the design's `box-shadow: 0 0 0 2000px`).
  static let reach: CGFloat = 2000
  /// How far the finder tightens as a code is read (`.screen.locked .finder`).
  static let lockedScale: CGFloat = 0.94
}

/// The scanner's viewfinder (`.finder`): a 0.42 black dim over everything but
/// a 248 pt rounded hole, and the hole's four white corner brackets.
struct ResonanceViewfinder: View {
  var center: CGPoint
  var isLocked: Bool
  var palette: ResonancePalette

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      ResonanceFinderDim()
        .fill(.black.opacity(0.42), style: FillStyle(eoFill: true))
      ResonanceFinderCorners()
    }
    .frame(width: ResonanceFinderMetrics.side, height: ResonanceFinderMetrics.side)
    .scaleEffect(isLocked && !reduceMotion ? ResonanceFinderMetrics.lockedScale : 1)
    .animation(ResonanceTunables.thumb.animation(reduceMotion: reduceMotion), value: isLocked)
    .position(x: center.x, y: center.y)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

/// The screen with the hole cut out, as the finder's box shadow paints it.
nonisolated private struct ResonanceFinderDim: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    let reach = ResonanceFinderMetrics.reach
    path.addRect(rect.insetBy(dx: -reach, dy: -reach))
    let radius = ResonanceFinderMetrics.radius
    path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
    return path
  }
}

/// The hole's four corner brackets: 2.5 pt of white inside its edge, each
/// following the 30 pt radius out of a 34 pt box, as CSS borders draw.
private struct ResonanceFinderCorners: View {
  var body: some View {
    Canvas { context, size in
      let radius = ResonanceFinderMetrics.radius
      let stroke = ResonanceFinderMetrics.stroke
      let corner = ResonanceFinderMetrics.corner
      var boxes = Path()
      for x in [0, size.width - corner] {
        for y in [0, size.height - corner] {
          boxes.addRect(CGRect(x: x, y: y, width: corner, height: corner))
        }
      }
      context.clip(to: boxes)
      let rect = CGRect(origin: .zero, size: size).insetBy(dx: stroke / 2, dy: stroke / 2)
      context.stroke(
        Path(roundedRect: rect, cornerRadius: radius - stroke / 2, style: .circular),
        with: .color(.white),
        lineWidth: stroke
      )
    }
  }
}

/// The scanner page (`.view[data-v="scan"]`): the nav row, the camera's
/// viewfinder with its hint and Paste Link, or what to do without a camera.
struct ResonanceScanPage: View {
  var screen: ResonanceScreen
  var geometry: ResonanceGeometry
  var palette: ResonancePalette
  var onCancel: () -> Void
  var onPaste: () -> Void
  var onOpenSettings: () -> Void
  /// The DEBUG lab's stand-in camera reads the clipboard when its finder is tapped.
  var onLabViewfinderTap: (() -> Void)?

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      accessibleFlow
    } else {
      fixedLayout
    }
  }

  /// Accessibility text sizes: the nav's two parts stacked, the words scrolling, the actions below.
  /// Over the live camera the viewfinder keeps the middle: the words sit with the actions.
  private var accessibleFlow: some View {
    ResonanceAccessibleFlow(geometry: geometry, reservesMark: !hasCameraLayout) {
      VStack(alignment: .leading, spacing: 8) {
        ResonanceGlassButton("Cancel", height: 34, palette: palette, action: onCancel)
        if hasCameraLayout { navTitle }
      }
    } content: {
      if !hasCameraLayout {
        VStack(spacing: 16) {
          navTitle
          ResonanceMessage(title: noCameraTitle, subtitle: noCameraSubtitle, palette: palette)
            .allowsHitTesting(false)
        }
      }
    } actions: {
      if hasCameraLayout {
        Text(screen.scanProblem ?? "Point at the code on your computer")
          .resonanceText(.body)
          .foregroundStyle(screen.scanProblem == nil ? palette.fg2 : palette.problem)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.bottom, 10)
          .allowsHitTesting(false)
        ResonanceGlassButton("Paste Link", glyph: .clipboard, height: 40, palette: palette, action: onPaste)
      } else {
        noCameraActions
      }
    }
  }

  private var navTitle: some View {
    Text("Scan Code")
      .resonanceText(.navTitle)
      .foregroundStyle(palette.fg)
      .accessibilityAddTraits(.isHeader)
      .allowsHitTesting(false)
  }

  @ViewBuilder private var noCameraActions: some View {
    switch screen.camera {
    case .denied:
      ResonancePrimaryButton("Open Settings", palette: palette, action: onOpenSettings)
      ResonanceQuietButton("Paste Link", palette: palette, action: onPaste)
    default:
      ResonancePrimaryButton("Paste Link", palette: palette, action: onPaste)
    }
  }

  private var fixedLayout: some View {
    ZStack(alignment: .topLeading) {
      if hasCameraLayout {
        cameraLayout
      } else {
        noCameraLayout
      }
      nav
    }
    .frame(maxWidth: 390, maxHeight: .infinity, alignment: .topLeading)
    .frame(maxWidth: .infinity)
    .ignoresSafeArea()
  }

  /// The design's live scanner: with the camera, or while the system asks.
  private var hasCameraLayout: Bool {
    guard let camera = screen.camera else { return true }
    return camera == .authorized || camera == .notDetermined
  }

  /// The hole's centre in the page's column: the mark's place on the scanner
  /// (`.scanhit`). The root draws the viewfinder itself, under the field.
  private var finderCenter: CGPoint {
    CGPoint(x: min(geometry.size.width, 390) / 2, y: geometry.placement(.scanLive).markY)
  }

  private var nav: some View {
    ZStack {
      Text("Scan Code")
        .resonanceText(.navTitle)
        .foregroundStyle(palette.fg)
        .accessibilityAddTraits(.isHeader)
        .allowsHitTesting(false)
      HStack(spacing: 0) {
        ResonanceGlassButton("Cancel", height: 34, palette: palette, action: onCancel)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 16)
    }
    .frame(maxWidth: .infinity)
    .frame(height: 44)
    .offset(y: geometry.top)
  }

  private var cameraLayout: some View {
    ZStack(alignment: .topLeading) {
      if let onLabViewfinderTap {
        Button(action: onLabViewfinderTap) {
          Color.clear
            .frame(width: ResonanceFinderMetrics.side, height: ResonanceFinderMetrics.side)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Scan the Code on the Clipboard")
        .position(x: finderCenter.x, y: finderCenter.y)
      }
      Text(screen.scanProblem ?? "Point at the code on your computer")
        .resonanceText(.body)
        .foregroundStyle(screen.scanProblem == nil ? palette.fg2 : palette.problem)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .offset(y: geometry.bottomAnchored(580))
        .allowsHitTesting(false)
      ResonanceActions(bottom: 42) {
        ResonanceGlassButton("Paste Link", glyph: .clipboard, height: 40, palette: palette, action: onPaste)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var noCameraLayout: some View {
    ZStack(alignment: .topLeading) {
      ResonanceMessage(title: noCameraTitle, subtitle: noCameraSubtitle, palette: palette)
        .offset(y: geometry.bottomAnchored(452))
        .allowsHitTesting(false)
      ResonanceActions(bottom: 28) { noCameraActions }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var noCameraTitle: String {
    screen.camera == .unavailable ? "No Camera Available" : "Camera Access Is Off"
  }

  private var noCameraSubtitle: AttributedString {
    if let scanProblem = screen.scanProblem {
      var text = AttributedString(scanProblem)
      text.foregroundColor = palette.problem
      return text
    }
    guard screen.camera == .unavailable else {
      return AttributedString("Allow camera access in Settings to scan a pairing code, or paste the link instead.")
    }
    var text = AttributedString("Copy the link that ")
    var command = AttributedString("opencode pair --remote")
    command.inlinePresentationIntent = .code
    text.append(command)
    text.append(AttributedString(" prints on your computer, then paste it here."))
    return text
  }
}
