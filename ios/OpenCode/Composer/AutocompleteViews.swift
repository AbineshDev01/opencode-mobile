import CoreGraphics
import QuartzCore
import SwiftUI
import UIKit

/// Filled 24×24 kind icons ported from the Round 2 web study (`autocomplete.js` `ICON`).
/// Every glyph is drawn on a 24 pt grid with even-odd fill at the same optical weight.
struct AutocompleteKindIcon: View {
  let kind: AutocompleteItem.Kind
  var size: CGFloat = 22
  var color: Color = .primary

  var body: some View {
    Path(Self.cgPath(for: kind, size: size))
      .fill(color, style: FillStyle(eoFill: true))
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }

  nonisolated static func cgPath(for kind: AutocompleteItem.Kind, size: CGFloat) -> CGPath {
    let scale = size / 24.0
    var scaleTransform = CGAffineTransform(scaleX: scale, y: scale)
    let base = CGMutablePath()

    switch kind {
    case .skill:
      // Upright adjustable wrench (`d="M10 1.88V5.5a2 2 0 0 0 4 0V1.88A5.5 5.5 0 0 1 13.9 12.16V20.1a1.9 1.9 0 0 1-3.8 0V12.16A5.5 5.5 0 0 1 10 1.88Z"`)
      // rotated 45° around (12, 12), translated (-0.48, -0.22), scaled 1.04.
      let wrench = CGMutablePath()
      let headCenter = CGPoint(x: 12, y: 7.02)
      let headRadius: CGFloat = 5.5
      let startRightAngle = atan2(1.88 - headCenter.y, 14.0 - headCenter.x)
      let endRightAngle = atan2(12.16 - headCenter.y, 13.9 - headCenter.x)
      let startLeftAngle = atan2(12.16 - headCenter.y, 10.1 - headCenter.x)
      let endLeftAngle = atan2(1.88 - headCenter.y, 10.0 - headCenter.x)

      wrench.move(to: CGPoint(x: 10, y: 1.88))
      wrench.addLine(to: CGPoint(x: 10, y: 5.5))
      wrench.addArc(
        center: CGPoint(x: 12, y: 5.5),
        radius: 2.0,
        startAngle: .pi,
        endAngle: 0,
        clockwise: true
      )
      wrench.addLine(to: CGPoint(x: 14, y: 1.88))
      wrench.addArc(
        center: headCenter,
        radius: headRadius,
        startAngle: startRightAngle,
        endAngle: endRightAngle,
        clockwise: false
      )
      wrench.addLine(to: CGPoint(x: 13.9, y: 20.1))
      wrench.addArc(
        center: CGPoint(x: 12, y: 20.1),
        radius: 1.9,
        startAngle: 0,
        endAngle: .pi,
        clockwise: false
      )
      wrench.addLine(to: CGPoint(x: 10.1, y: 12.16))
      wrench.addArc(
        center: headCenter,
        radius: headRadius,
        startAngle: startLeftAngle,
        endAngle: endLeftAngle,
        clockwise: false
      )
      wrench.closeSubpath()

      var t = CGAffineTransform.identity
      t = t.translatedBy(x: 12, y: 12)
      t = t.rotated(by: .pi / 4)
      t = t.translatedBy(x: -12, y: -12)
      t = t.translatedBy(x: -0.48, y: -0.22)
      t = t.scaledBy(x: 1.04, y: 1.04)
      base.addPath(wrench, transform: t)

    case .agent:
      // `<circle cx="12" cy="7.6" r="4.1"/><path d="M4.6 19.4c0-3.9 3.3-6.4 7.4-6.4s7.4 2.5 7.4 6.4a1.1 1.1 0 0 1-1.1 1.1H5.7a1.1 1.1 0 0 1-1.1-1.1Z"/>`
      base.addEllipse(in: CGRect(x: 12 - 4.1, y: 7.6 - 4.1, width: 8.2, height: 8.2))
      base.move(to: CGPoint(x: 4.6, y: 19.4))
      base.addCurve(
        to: CGPoint(x: 12.0, y: 13.0),
        control1: CGPoint(x: 4.6, y: 15.5),
        control2: CGPoint(x: 7.9, y: 13.0)
      )
      base.addCurve(
        to: CGPoint(x: 19.4, y: 19.4),
        control1: CGPoint(x: 16.1, y: 13.0),
        control2: CGPoint(x: 19.4, y: 15.5)
      )
      base.addArc(
        center: CGPoint(x: 18.3, y: 19.4),
        radius: 1.1,
        startAngle: 0,
        endAngle: .pi / 2,
        clockwise: false
      )
      base.addLine(to: CGPoint(x: 5.7, y: 20.5))
      base.addArc(
        center: CGPoint(x: 5.7, y: 19.4),
        radius: 1.1,
        startAngle: .pi / 2,
        endAngle: .pi,
        clockwise: false
      )
      base.closeSubpath()

    case .file:
      // `<path d="M7.2 3h6.3v4.7c0 .9.7 1.6 1.6 1.6h4.4V19a2 2 0 0 1-2 2H7.2a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Z"/><path d="M15 3.4l4.1 4.4h-3.6a.5.5 0 0 1-.5-.5Z"/>`
      base.move(to: CGPoint(x: 7.2, y: 3.0))
      base.addLine(to: CGPoint(x: 13.5, y: 3.0))
      base.addLine(to: CGPoint(x: 13.5, y: 7.7))
      base.addCurve(
        to: CGPoint(x: 15.1, y: 9.3),
        control1: CGPoint(x: 13.5, y: 8.6),
        control2: CGPoint(x: 14.2, y: 9.3)
      )
      base.addLine(to: CGPoint(x: 19.5, y: 9.3))
      base.addLine(to: CGPoint(x: 19.5, y: 19.0))
      base.addArc(
        center: CGPoint(x: 17.5, y: 19.0),
        radius: 2.0,
        startAngle: 0,
        endAngle: .pi / 2,
        clockwise: false
      )
      base.addLine(to: CGPoint(x: 7.2, y: 21.0))
      base.addArc(
        center: CGPoint(x: 7.2, y: 19.0),
        radius: 2.0,
        startAngle: .pi / 2,
        endAngle: .pi,
        clockwise: false
      )
      base.addLine(to: CGPoint(x: 5.2, y: 5.0))
      base.addArc(
        center: CGPoint(x: 7.2, y: 5.0),
        radius: 2.0,
        startAngle: .pi,
        endAngle: -.pi / 2,
        clockwise: false
      )
      base.closeSubpath()

      base.move(to: CGPoint(x: 15.0, y: 3.4))
      base.addLine(to: CGPoint(x: 19.1, y: 7.8))
      base.addLine(to: CGPoint(x: 15.5, y: 7.8))
      base.addArc(
        center: CGPoint(x: 15.5, y: 7.3),
        radius: 0.5,
        startAngle: .pi / 2,
        endAngle: .pi,
        clockwise: false
      )
      base.closeSubpath()

    case .session:
      // Speech bubble: a rounded body with its tail at the lower left, one contour.
      base.move(to: CGPoint(x: 7.6, y: 4.0))
      base.addArc(tangent1End: CGPoint(x: 20.6, y: 4.0), tangent2End: CGPoint(x: 20.6, y: 16.6), radius: 4.2)
      base.addArc(tangent1End: CGPoint(x: 20.6, y: 16.6), tangent2End: CGPoint(x: 3.4, y: 16.6), radius: 4.2)
      base.addLine(to: CGPoint(x: 12.4, y: 16.6))
      base.addLine(to: CGPoint(x: 7.4, y: 20.6))
      base.addLine(to: CGPoint(x: 8.2, y: 16.6))
      base.addArc(tangent1End: CGPoint(x: 3.4, y: 16.6), tangent2End: CGPoint(x: 3.4, y: 4.0), radius: 4.2)
      base.addArc(tangent1End: CGPoint(x: 3.4, y: 4.0), tangent2End: CGPoint(x: 20.6, y: 4.0), radius: 4.2)
      base.closeSubpath()

    case .command:
      // `<path d="M8.4 3.6h7.2a4.8 4.8 0 0 1 4.8 4.8v7.2a4.8 4.8 0 0 1-4.8 4.8H8.4a4.8 4.8 0 0 1-4.8-4.8V8.4a4.8 4.8 0 0 1 4.8-4.8Z M13.9 7.1l1.7.8-5.5 9-1.7-.8Z"/>`
      base.addRoundedRect(
        in: CGRect(x: 3.6, y: 3.6, width: 16.8, height: 16.8),
        cornerWidth: 4.8,
        cornerHeight: 4.8
      )
      base.move(to: CGPoint(x: 13.9, y: 7.1))
      base.addLine(to: CGPoint(x: 15.6, y: 7.9))
      base.addLine(to: CGPoint(x: 10.1, y: 16.9))
      base.addLine(to: CGPoint(x: 8.4, y: 16.1))
      base.closeSubpath()

    case .empty:
      // `<path d="M10.5 3.5a7 7 0 1 1 0 14 7 7 0 1 1 0-14Z M10.5 6a4.5 4.5 0 1 0 0 9 4.5 4.5 0 1 0 0-9Z M16.5 14.8l4.3 4.3a1.2 1.2 0 0 1-1.7 1.7l-4.3-4.3Z"/>`
      base.addEllipse(in: CGRect(x: 3.5, y: 3.5, width: 14.0, height: 14.0))
      base.addEllipse(in: CGRect(x: 6.0, y: 6.0, width: 9.0, height: 9.0))
      base.move(to: CGPoint(x: 16.5, y: 14.8))
      base.addLine(to: CGPoint(x: 20.8, y: 19.1))
      base.addArc(
        center: CGPoint(x: 19.95, y: 19.95),
        radius: 1.2,
        startAngle: -.pi / 4,
        endAngle: 3 * .pi / 4,
        clockwise: false
      )
      base.addLine(to: CGPoint(x: 14.8, y: 16.5))
      base.closeSubpath()
    }

    return base.copy(using: &scaleTransform) ?? base
  }
}

/// UIKit view rendering the same filled 24×24 kind icon via `CAShapeLayer`.
final class AutocompleteKindIconView: UIView {
  var kind: AutocompleteItem.Kind = .skill {
    didSet {
      guard kind != oldValue else { return }
      setNeedsLayout()
    }
  }

  var iconColor: UIColor = .label {
    didSet {
      shapeLayer.fillColor = iconColor.cgColor
    }
  }

  override class var layerClass: AnyClass { CAShapeLayer.self }

  private var shapeLayer: CAShapeLayer { layer as! CAShapeLayer }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    backgroundColor = .clear
    shapeLayer.fillRule = .evenOdd
    shapeLayer.fillColor = iconColor.cgColor
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    let size = min(bounds.width, bounds.height)
    guard size > 0 else { return }
    shapeLayer.path = AutocompleteKindIcon.cgPath(for: kind, size: size)
    shapeLayer.fillColor = iconColor.cgColor
  }
}

/// The growing autocomplete list mounted in `ComposerSurface`'s `panel`.
struct ComposerAutocompletePanel: View {
  let controller: AutocompleteMotionController
  let onSelectRow: (String) -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @State private var touch = AutocompleteTouchTracker()

#if DEBUG || PERF
  private static let tracesGlass = ProcessInfo.processInfo.arguments.contains("-lab-glass-trace")
#else
  private static let tracesGlass = false
#endif

  var body: some View {
    let scale = max(displayScale, 1)
    let frame = controller.currentFrame
    let params = controller.simulation.params
    let panelHeight = AutocompleteSimulation.snapAnchoredSpan(
      anchoredEnd: 0,
      rawSpan: max(frame.glassLift, frame.restingLift),
      scale: scale
    ).span
    let pad = AutocompleteSimulation.snapEdge(frame.padding, scale: scale)
    ZStack(alignment: .bottom) {
      if frame.isShown, frame.listHeight > 0.5 {
        listWindow(frame: frame, params: params, scale: scale)
          .padding(.horizontal, pad)
          .padding(.top, pad)
          .scaleEffect(frame.contentScale, anchor: .bottom)
          .blur(radius: frame.contentBlur)
          .opacity(Double(frame.contentAlpha))
      }
    }
    .frame(maxWidth: .infinity, minHeight: panelHeight, maxHeight: panelHeight, alignment: .bottom)
    .onChange(of: displayScale, initial: true) { _, next in
      if next > 0 { controller.updateDisplayScale(next) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Autocomplete suggestions")
    .accessibilityIdentifier("composer-autocomplete-list")
    .background {
      if Self.tracesGlass {
        Color.clear
          .frame(width: 1, height: 1)
          .accessibilityElement()
          .accessibilityIdentifier("autocomplete-glass-trace")
          .accessibilityValue(controller.traceSummary)
      }
    }
  }

  @ViewBuilder
  private func listWindow(
    frame: AutocompleteSimulation.Frame,
    params: AutocompleteParameters,
    scale: CGFloat
  ) -> some View {
    let listWidth = max(1, AutocompleteSimulation.snapEdge(frame.listWidth, scale: scale))
    let listHeight = max(
      1,
      AutocompleteSimulation.snapAnchoredSpan(
        anchoredEnd: 0,
        rawSpan: frame.listHeight,
        scale: scale
      ).span
    )
    ZStack(alignment: .topLeading) {
      if let hi = frame.highlight, hi.alpha > 0.002 {
        let hiRect = AutocompleteSimulation.snapRectEdges(hi.rect, scale: scale)
        if hiRect.width > 0.5, hiRect.height > 0.5 {
          RoundedRectangle(cornerRadius: hi.cornerRadius, style: .continuous)
            .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
            .frame(width: hiRect.width, height: hiRect.height)
            .offset(x: hiRect.minX, y: hiRect.minY)
            .opacity(Double(hi.alpha))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }

      ForEach(frame.rows) { row in
        if row.alpha > 0.002, row.rect.width > 0.2, row.rect.height > 0.2 {
          rowSlot(row: row, params: params, scale: scale)
            .zIndex(row.isLeaving ? 0 : 1)
        }
      }
    }
    .frame(width: listWidth, height: listHeight, alignment: .topLeading)
    .clipped()
    .mask {
      edgeFadeMask(edgeFade: frame.edgeFade, height: listHeight)
    }
    .contentShape(.rect)
    // One recognizer owns the list: a touch scrolls once it passes the tap
    // slop and never picks a row after that; a touch that stays within it
    // picks the row it lifts on (OC-474).
    .gesture(
      DragGesture(minimumDistance: 0, coordinateSpace: .local)
        .onChanged { value in
          if let dy = touch.move(start: value.startLocation, to: value.location) {
            controller.scroll(by: dy)
          }
        }
        .onEnded { value in
          controller.endScroll()
          guard let point = touch.end(start: value.startLocation, at: value.location),
                let rowID = AutocompleteTouchTracker.selectableRow(at: point, in: controller.currentFrame.rows)
          else { return }
          onSelectRow(rowID)
        }
    )
  }

  @ViewBuilder
  private func rowSlot(
    row: AutocompleteSimulation.DrawnRow,
    params: AutocompleteParameters,
    scale: CGFloat
  ) -> some View {
    let slotRect = AutocompleteSimulation.snapRectEdges(row.rect, scale: scale)
    let fullWidth = max(1, AutocompleteSimulation.snapEdge(row.fullSize.width, scale: scale))
    let fullHeight = max(1, AutocompleteSimulation.snapEdge(row.fullSize.height, scale: scale))
    let innerOffsetX = AutocompleteSimulation.snapEdge((slotRect.width - fullWidth) / 2, scale: scale)
    let innerOffsetY = AutocompleteSimulation.snapEdge((slotRect.height - fullHeight) / 2, scale: scale)

    let inner = rowInnerContent(item: row.item, params: params)
      .frame(width: fullWidth, height: fullHeight)
      .scaleEffect(row.scale)
      .offset(x: innerOffsetX, y: innerOffsetY)

    let slotView = ZStack(alignment: .topLeading) {
      inner
    }
    .frame(width: slotRect.width, height: slotRect.height, alignment: .topLeading)
    .clipShape(.rect(cornerRadius: row.cornerRadius))
    .blur(radius: row.blur)
    .opacity(Double(row.alpha))
    .contentShape(.rect)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(row.item.accessibilityLabel)
    .accessibilityIdentifier("autocomplete-row-\(row.id)")

    if row.item.isSelectable && !row.isLeaving {
      // Touches reach the list's single recognizer; VoiceOver activates here.
      slotView
        .accessibilityAddTraits(row.isHighlighted ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction { onSelectRow(row.id) }
        .offset(x: slotRect.minX, y: slotRect.minY)
    } else {
      slotView
        .allowsHitTesting(false)
        .offset(x: slotRect.minX, y: slotRect.minY)
    }
  }

  private func rowInnerContent(
    item: AutocompleteItem,
    params: AutocompleteParameters
  ) -> some View {
    let isMuted = item.kind == .empty
    let iconColor: Color = if isMuted {
      Color(.secondaryLabel)
    } else if colorScheme == .dark {
      Color(red: 214 / 255, green: 214 / 255, blue: 218 / 255)
    } else {
      Color.primary.opacity(0.82)
    }
    let titleColor: Color = isMuted
      ? Color(.secondaryLabel)
      : (colorScheme == .dark ? Color(red: 242 / 255, green: 242 / 255, blue: 244 / 255) : Color.primary)
    let kindColor: Color = colorScheme == .dark
      ? Color(red: 139 / 255, green: 139 / 255, blue: 144 / 255)
      : Color(.secondaryLabel)

    return HStack(spacing: 10) {
      AutocompleteKindIcon(kind: item.kind, size: params.iconSize, color: iconColor)
      Text(item.title)
        .font(.body)
        .foregroundStyle(titleColor)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 8)
      if !item.label.isEmpty {
        Text(item.label)
          .font(.subheadline.monospacedDigit())
          .foregroundStyle(kindColor)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, params.rowInset)
  }

  private func edgeFadeMask(
    edgeFade: AutocompleteSimulation.EdgeFadeMask,
    height: CGFloat
  ) -> some View {
    let fade = max(1, min(edgeFade.fadeLength, height / 2))
    let topStop = min(0.49, max(0.001, fade / max(height, 1)))
    let bottomStop = max(0.51, min(0.999, 1 - fade / max(height, 1)))
    return LinearGradient(
      stops: [
        .init(color: .black.opacity(Double(edgeFade.topEdgeAlpha)), location: 0),
        .init(color: .black, location: topStop),
        .init(color: .black, location: bottomStop),
        .init(color: .black.opacity(Double(edgeFade.bottomEdgeAlpha)), location: 1),
      ],
      startPoint: .top,
      endPoint: .bottom
    )
  }
}

/// Renders in-flight chips lifting off from the chosen highlight row and landing
/// on their inline chip slot in the composer. Solid opaque throughout flight.
struct AutocompleteFlightOverlay: View {
  let controller: AutocompleteMotionController
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @ScaledMetric(relativeTo: .body) private var scaledRowFontSize: CGFloat = 17
  @ScaledMetric(relativeTo: .subheadline) private var scaledChipFontSize: CGFloat = AutocompleteChipMetrics.fontSize

  var body: some View {
    let scale = max(displayScale, 1)
    let frame = controller.currentFrame
    let params = controller.simulation.params
    ZStack(alignment: .topLeading) {
      ForEach(frame.flights) { flight in
        flightView(flight: flight, params: params, scale: scale)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func flightView(
    flight: AutocompleteSimulation.ChipFlight,
    params: AutocompleteParameters,
    scale: CGFloat
  ) -> some View {
    let rect = flight.rect(scale: scale)
    let t = flight.smoothProgress
    let inset = params.rowInset + (AutocompleteChipMetrics.leadingPad - params.rowInset) * t
    let iconSize = params.iconSize + (AutocompleteChipMetrics.iconSize - params.iconSize) * t
    let gap: CGFloat = 10 + (AutocompleteChipMetrics.gap - 10) * t
    let fontSize: CGFloat = scaledRowFontSize + (scaledChipFontSize - scaledRowFontSize) * t
    let hiTone = colorScheme == .dark ? AutocompleteChipMetrics.highlightToneDark : AutocompleteChipMetrics.highlightToneLight
    let chipTone = colorScheme == .dark ? AutocompleteChipMetrics.chipToneDark : AutocompleteChipMetrics.chipToneLight
    let tone = round(hiTone + (chipTone - hiTone) * t)
    let fill = Color(
      red: Double(tone) / 255.0,
      green: Double(tone) / 255.0,
      blue: Double(min(255, tone + 3)) / 255.0
    )
    let iconColor = colorScheme == .dark
      ? Color(red: 212 / 255, green: 212 / 255, blue: 216 / 255)
      : Color.primary.opacity(0.8)
    let textColor = colorScheme == .dark
      ? Color(red: 242 / 255, green: 242 / 255, blue: 244 / 255)
      : Color.primary
    let kindColor = colorScheme == .dark
      ? Color(red: 139 / 255, green: 139 / 255, blue: 144 / 255)
      : Color(.secondaryLabel)

    return HStack(spacing: gap) {
      AutocompleteKindIcon(kind: flight.item.kind, size: iconSize, color: iconColor)
      Text(flight.item.title)
        .font(.system(size: fontSize, weight: .medium))
        .foregroundStyle(textColor)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
      Spacer(minLength: 0)
      if !flight.item.label.isEmpty, flight.kindAlpha > 0.01 {
        Text(flight.item.label)
          .font(.subheadline)
          .foregroundStyle(kindColor)
          .opacity(Double(flight.kindAlpha))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
    .padding(.leading, inset)
    .padding(.trailing, AutocompleteChipMetrics.trailingPad)
    .frame(width: max(0, rect.width), height: max(0, rect.height), alignment: .leading)
    .background(fill)
    .clipShape(.rect(cornerRadius: flight.currentRadius))
    .offset(x: rect.minX, y: rect.minY)
  }
}

/// Solid opaque inline chip view placed over its token range inside `ImagePasteTextView`.
final class AutocompleteChipView: UIControl {
  let chipID: UUID
  private let iconView = AutocompleteKindIconView()
  private let titleLabel = UILabel()
  var onActivate: ((UUID) -> Void)?

  init(chip: ComposerAutocompleteChip) {
    self.chipID = chip.id
    super.init(frame: .zero)
    clipsToBounds = true
    layer.cornerRadius = AutocompleteChipMetrics.cornerRadius
    layer.cornerCurve = .continuous

    iconView.kind = chip.item.kind
    addSubview(iconView)

    titleLabel.text = chip.item.title
    titleLabel.font = AutocompleteChipMetrics.scaledFont(for: traitCollection)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.numberOfLines = 1
    addSubview(titleLabel)

    isAccessibilityElement = true
    accessibilityLabel = chip.item.accessibilityLabel
    accessibilityHint = "Double-tap to remove"
    accessibilityTraits = [.button]
    accessibilityIdentifier = "composer-chip-\(chip.item.id)"

    addTarget(self, action: #selector(handleTap), for: .touchUpInside)
    registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
      self.titleLabel.font = AutocompleteChipMetrics.scaledFont(for: self.traitCollection)
      self.updateColors()
      self.setNeedsLayout()
    }
    updateColors()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(with chip: ComposerAutocompleteChip) {
    iconView.kind = chip.item.kind
    if titleLabel.text != chip.item.title {
      titleLabel.text = chip.item.title
    }
    accessibilityLabel = chip.item.accessibilityLabel
    accessibilityIdentifier = "composer-chip-\(chip.item.id)"
    updateColors()
  }

  private func updateColors() {
    let isDark = traitCollection.userInterfaceStyle != .light
    let tone = isDark ? AutocompleteChipMetrics.chipToneDark : AutocompleteChipMetrics.chipToneLight
    backgroundColor = UIColor(
      red: tone / 255.0,
      green: tone / 255.0,
      blue: min(255, tone + 3) / 255.0,
      alpha: 1.0
    )
    iconView.iconColor = isDark
      ? UIColor(red: 212 / 255.0, green: 212 / 255.0, blue: 216 / 255.0, alpha: 1.0)
      : UIColor.label.withAlphaComponent(0.82)
    titleLabel.textColor = isDark
      ? UIColor(red: 242 / 255.0, green: 242 / 255.0, blue: 244 / 255.0, alpha: 1.0)
      : UIColor.label
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let scale = max(traitCollection.displayScale, 1)
    let iconSize = AutocompleteChipMetrics.iconSize
    let x0 = AutocompleteChipMetrics.leadingPad
    let iconY = AutocompleteSimulation.snapEdge((bounds.height - iconSize) / 2, scale: scale)
    iconView.frame = CGRect(x: x0, y: iconY, width: iconSize, height: iconSize)
    let textX = x0 + iconSize + AutocompleteChipMetrics.gap
    let textW = max(0, bounds.width - textX - AutocompleteChipMetrics.trailingPad)
    titleLabel.frame = CGRect(x: textX, y: 0, width: textW, height: bounds.height)
  }

  @objc private func handleTap() {
    onActivate?(chipID)
  }
}

#if DEBUG
/// Counts the composer text's costly work while a test is watching.
enum ComposerTextPerfProbe {
  static var isEnabled = false
  /// Passes that rewrote the attributes of the whole draft.
  static var fullStylings = 0
  /// Text measurements that ran TextKit's layout (not answered from the cache).
  static var measurements = 0

  static func reset() {
    fullStylings = 0
    measurements = 0
  }

  static func count(_ counter: inout Int) {
    if isEnabled { counter += 1 }
  }
}
#endif

/// Bridges `ImagePasteTextView` with Composer Autocomplete:
/// - Styles the active `@` or `/` trigger in `#9cc0ff`
/// - Keeps inline chip tokens whole on a single line (`NSTextLayoutManagerDelegate`)
/// - Overlays solid opaque `AutocompleteChipView`s on chip token ranges
/// - Intercepts hardware keyboard arrows, Escape, Tab, and Return while the popover is open
@MainActor
final class ComposerAutocompleteTextBridge: NSObject, NSTextLayoutManagerDelegate {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor
  private var lastMarkedTriggerRange: NSRange?

  weak var textView: UITextView? {
    didSet {
      guard textView !== oldValue else { return }
      if oldValue?.textLayoutManager?.delegate === self {
        oldValue?.textLayoutManager?.delegate = nil
      }
      textView?.textLayoutManager?.delegate = self
      styled = nil
      lastStyledChipMaxWidth = nil
      lastMarkedTriggerRange = nil
    }
  }

  var isEnabled = false
  var isOpen = false
  var hasSelectableRow = false
  var activeTrigger: AutocompleteTrigger?
  var chips: [ComposerAutocompleteChip] = []
  var caretUTF16Offset: Int?
  weak var motionController: AutocompleteMotionController?

  var onMoveHighlight: ((Int) -> Void)?
  var onConfirmSelection: (() -> Void)?
  var onDismiss: (() -> Void)?
  var onDeleteChip: ((UUID) -> Void)?
  var onCaretChanged: ((Int?) -> Void)?

  private var chipViews: [UUID: AutocompleteChipView] = [:]
  private var resolvedChipRanges: [(chip: ComposerAutocompleteChip, range: NSRange)] = []
  private var chipBreakRanges: [NSRange] = []
  private var isUpdatingAttributes = false
  private var isUpdatingProgrammaticText = false
  private var lastSentCaretOffset: Int?
  /// What the text storage was last styled for. Plain text typed after it
  /// takes the typing attributes, so while nothing is styled (no trigger,
  /// no chips) a keystroke leaves the storage alone: rewriting its whole
  /// range would have the text laid out again from the top.
  private var styled: Styled?
  private var lastStyledChipMaxWidth: CGFloat?
  /// Bumped each time the storage's attributes are rewritten, which can
  /// change the text's measured size (`ImagePasteTextView.sizeThatFits`).
  private(set) var stylingGeneration = 0

  private struct Styled: Equatable {
    var font: UIFont
    var isDark: Bool
    /// A trigger or a chip was styled, so the next pass resets the text.
    var hasMarks: Bool
  }

  func beginProgrammaticTextUpdate() {
    isUpdatingProgrammaticText = true
    // Text set in code doesn't carry the typing attributes.
    styled = nil
    lastStyledChipMaxWidth = nil
    lastMarkedTriggerRange = nil
  }

  /// Attaches `textView` and binds `NSTextLayoutManagerDelegate` on TextKit 2
  /// without triggering a TextKit 1 fallback.
  func attach(to textView: UITextView) {
    self.textView = textView
    if textView.textLayoutManager?.delegate !== self {
      textView.textLayoutManager?.delegate = self
    }
  }

  func needsRestyleForWidth(_ width: CGFloat, in textView: UITextView) -> Bool {
    guard isEnabled, !chips.isEmpty else { return false }
    let targetMaxWidth = maxTextWidth(in: textView, availableWidth: width)
    guard let lastStyledChipMaxWidth else { return true }
    return abs(lastStyledChipMaxWidth - targetMaxWidth) > 0.5
  }

  func endProgrammaticTextUpdate() {
    isUpdatingProgrammaticText = false
  }

  func syncLastSentCaretOffset() {
    lastSentCaretOffset = caretUTF16Offset
  }

  func sync(in textView: UITextView) {
    attach(to: textView)
    guard isEnabled else {
      clearAllChipViews()
      return
    }
    lastSentCaretOffset = caretUTF16Offset
    applyTextStyling(in: textView)
    layoutChips(in: textView)
  }

  func notifyCaretAfterEditIfNeeded(in textView: UITextView) {
    emitCaretIfNeeded(in: textView, textLength: textView.textStorage.length, requireDiffFromState: true)
  }

  /// Where an edit left the caret, for the edit's own action
  /// (`ComposerAutocompleteAction.textEdited`): what
  /// `notifyCaretAfterEditIfNeeded` would have sent on its own.
  func caretUpdateAfterEdit(in textView: UITextView) -> ComposerAutocompleteAction.CaretUpdate {
    guard isEnabled, !isUpdatingAttributes, !isUpdatingProgrammaticText, textView.markedTextRange == nil else { return .unchanged }
    let actual = normalizedCaretOffset(in: textView, textLength: textView.textStorage.length)
    guard actual != caretUTF16Offset, actual != lastSentCaretOffset else { return .unchanged }
    lastSentCaretOffset = actual
    return .moved(actual)
  }

  func selectionDidChange(in textView: UITextView, committedText: String) {
    let length = textView.textStorage.length
    guard length == committedText.utf16.count else { return }
    if length <= ImagePasteTextView.maxFullLayoutLength, (textView.text ?? "") != committedText {
      return
    }
    emitCaretIfNeeded(in: textView, textLength: length, requireDiffFromState: false)
  }

  private func emitCaretIfNeeded(in textView: UITextView, textLength: Int, requireDiffFromState: Bool) {
    guard isEnabled, !isUpdatingAttributes, !isUpdatingProgrammaticText, textView.markedTextRange == nil else { return }
    let actual = normalizedCaretOffset(in: textView, textLength: textLength)
    if requireDiffFromState, actual == caretUTF16Offset { return }
    guard actual != lastSentCaretOffset else { return }
    lastSentCaretOffset = actual
    onCaretChanged?(actual)
  }

  private func normalizedCaretOffset(in textView: UITextView, textLength: Int) -> Int? {
    let selected = textView.selectedRange
    if selected.length > 0 { return 0 }
    return selected.location < textLength ? selected.location : nil
  }

  private func maxTextWidth(in textView: UITextView, availableWidth: CGFloat? = nil) -> CGFloat {
    let width = availableWidth ?? textView.bounds.width
    let horizontalInsets = textView.textContainerInset.left
      + textView.textContainerInset.right
      + textView.textContainer.lineFragmentPadding * 2
    return max(80, width - horizontalInsets)
  }

  private func clearAllChipViews() {
    for view in chipViews.values {
      view.removeFromSuperview()
    }
    chipViews.removeAll()
    resolvedChipRanges.removeAll()
    chipBreakRanges.removeAll()
    lastStyledChipMaxWidth = nil
  }

  /// Styles the draft text and reserves each chip token's exact visual width so
  /// chips wrap whole and never overflow the text view.
  func applyTextStyling(in textView: UITextView, availableWidth: CGFloat? = nil) {
    guard isEnabled, !isUpdatingAttributes else { return }
    attach(to: textView)
    guard textView.markedTextRange == nil else { return }
    let storage = textView.textStorage
    let fullLength = storage.length
    let baseFont = textView.font ?? .preferredFont(forTextStyle: .body)
    let isDark = textView.traitCollection.userInterfaceStyle != .light
    let baseColor = UIColor.label
    let triggerColor = isDark
      ? UIColor(red: 156 / 255.0, green: 192 / 255.0, blue: 255 / 255.0, alpha: 1.0)
      : UIColor.systemBlue

    let chipText: String? = chips.isEmpty ? nil : (textView.text ?? "")
    resolvedChipRanges = chipText.map { AutocompleteTrigger.resolvedChipRanges(in: $0, chips: chips) } ?? []
    chipBreakRanges = resolvedChipRanges.map(\.range)
    let maxTextWidth = maxTextWidth(in: textView, availableWidth: availableWidth)
    let validTriggerRange = isOpen
      ? activeTrigger.flatMap { $0.nsRange.location != NSNotFound && NSMaxRange($0.nsRange) <= fullLength ? $0.nsRange : nil }
      : nil
    let marksTrigger = validTriggerRange != nil
    let next = Styled(font: baseFont, isDark: isDark, hasMarks: marksTrigger || !resolvedChipRanges.isEmpty)
    // Plain text, styled plain last time with the same font: nothing to do.
    if !next.hasMarks, let styled, styled == next {
      lastStyledChipMaxWidth = nil
      return
    }
    // Never rewrite attributes across a 50–200 KB chip-free draft (#348): only
    // touch the active/previous <=512-UTF16 trigger span when one is open.
    if fullLength > ImagePasteTextView.maxFullLayoutLength, resolvedChipRanges.isEmpty {
      styled = next
      lastStyledChipMaxWidth = nil
      isUpdatingAttributes = true
      defer { isUpdatingAttributes = false }
      let prevRange = lastMarkedTriggerRange
      let editTriggerOnly = {
        storage.beginEditing()
        if let prev = prevRange {
          let clamped = NSIntersectionRange(prev, NSRange(location: 0, length: fullLength))
          if clamped.length > 0 {
            storage.addAttribute(.foregroundColor, value: baseColor, range: clamped)
          }
        }
        if let range = validTriggerRange, range.length > 0 {
          storage.addAttribute(.foregroundColor, value: triggerColor, range: range)
        }
        storage.endEditing()
      }
      if let contentManager = textView.textLayoutManager?.textContentManager, !contentManager.hasEditingTransaction {
        contentManager.performEditingTransaction(editTriggerOnly)
      } else {
        editTriggerOnly()
      }
      lastMarkedTriggerRange = validTriggerRange
      textView.typingAttributes = [
        .font: baseFont,
        .foregroundColor: baseColor,
        .kern: 0,
      ]
      return
    }
    lastMarkedTriggerRange = validTriggerRange
    styled = next
    lastStyledChipMaxWidth = resolvedChipRanges.isEmpty ? nil : maxTextWidth

    isUpdatingAttributes = true
    defer { isUpdatingAttributes = false }

    #if DEBUG
    ComposerTextPerfProbe.count(&ComposerTextPerfProbe.fullStylings)
    #endif
    stylingGeneration &+= 1
    let selected = textView.selectedRange
    let editAttributes = {
      storage.beginEditing()
      if fullLength > 0 {
        let fullRange = NSRange(location: 0, length: fullLength)
        storage.addAttributes(
          [
            .font: baseFont,
            .foregroundColor: baseColor,
            .kern: 0,
          ],
          range: fullRange
        )

        if let range = validTriggerRange, range.length > 0 {
          storage.addAttribute(.foregroundColor, value: triggerColor, range: range)
        }

        if !self.resolvedChipRanges.isEmpty {
          let nsText = (chipText ?? "") as NSString
          for entry in self.resolvedChipRanges where NSMaxRange(entry.range) <= fullLength && entry.range.length > 0 {
            Self.styleChipToken(
              entry: entry,
              in: storage,
              text: nsText,
              baseFont: baseFont,
              maxTextWidth: maxTextWidth,
              traitCollection: textView.traitCollection
            )
          }
        }
      }
      storage.endEditing()
    }
    if let contentManager = textView.textLayoutManager?.textContentManager, !contentManager.hasEditingTransaction {
      contentManager.performEditingTransaction(editAttributes)
    } else {
      editAttributes()
    }
    textView.typingAttributes = [
      .font: baseFont,
      .foregroundColor: baseColor,
      .kern: 0,
    ]
    if textView.selectedRange != selected, NSMaxRange(selected) <= storage.length {
      textView.selectedRange = selected
    }
  }

  private static func styleChipToken(
    entry: (chip: ComposerAutocompleteChip, range: NSRange),
    in storage: NSTextStorage,
    text: NSString,
    baseFont: UIFont,
    maxTextWidth: CGFloat,
    traitCollection: UITraitCollection
  ) {
    let targetWidth = AutocompleteChipMetrics.width(
      for: entry.chip.item.title,
      maxWidth: maxTextWidth,
      traitCollection: traitCollection
    )
    let tokenString = text.substring(with: entry.range) as NSString
    var rawWidth = ceil(tokenString.size(withAttributes: [.font: baseFont]).width)
    if rawWidth <= targetWidth || entry.range.length == 1 {
      var chipFont = baseFont
      if rawWidth > targetWidth, rawWidth > 1 {
        let scaledSize = max(1, floor(baseFont.pointSize * (targetWidth / rawWidth) * 10) / 10)
        chipFont = baseFont.withSize(scaledSize)
        rawWidth = ceil(tokenString.size(withAttributes: [.font: chipFont]).width)
      }
      storage.addAttributes(
        [
          .font: chipFont,
          .foregroundColor: UIColor.clear,
        ],
        range: entry.range
      )
    } else {
      // Keep the leading character at `baseFont` so the line fragment keeps
      // the body line height even when a long session title scales down.
      let firstRange = NSIntersectionRange(
        entry.range,
        text.rangeOfComposedCharacterSequence(at: entry.range.location)
      )
      let firstWidth = ceil((text.substring(with: firstRange) as NSString).size(withAttributes: [.font: baseFont]).width)
      let restStart = NSMaxRange(firstRange)
      let restRange = NSRange(location: restStart, length: NSMaxRange(entry.range) - restStart)
      storage.addAttributes(
        [
          .font: baseFont,
          .foregroundColor: UIColor.clear,
        ],
        range: firstRange
      )
      if restRange.length > 0 {
        let restString = text.substring(with: restRange) as NSString
        let budget = max(1, targetWidth - firstWidth)
        let unscaledRest = max(1, ceil(restString.size(withAttributes: [.font: baseFont]).width))
        var scaledSize = max(0.5, floor(baseFont.pointSize * (budget / unscaledRest) * 10) / 10)
        var restFont = baseFont.withSize(scaledSize)
        var restWidth = ceil(restString.size(withAttributes: [.font: restFont]).width)
        var attempts = 0
        while firstWidth + restWidth > targetWidth, scaledSize > 0.5, attempts < 6 {
          scaledSize = max(0.5, scaledSize * 0.85)
          restFont = baseFont.withSize(scaledSize)
          restWidth = ceil(restString.size(withAttributes: [.font: restFont]).width)
          attempts += 1
        }
        storage.addAttributes(
          [
            .font: restFont,
            .foregroundColor: UIColor.clear,
          ],
          range: restRange
        )
        rawWidth = firstWidth + restWidth
      } else {
        rawWidth = firstWidth
      }
    }
    // Hide the underlying token ink beneath the solid chip view and pad the
    // final character's advance so TextKit 2 reserves the chip's exact width.
    let extra = max(0, targetWidth - rawWidth)
    let lastCharRange = NSIntersectionRange(
      entry.range,
      text.rangeOfComposedCharacterSequence(at: NSMaxRange(entry.range) - 1)
    )
    if lastCharRange.length > 0 {
      storage.addAttribute(.kern, value: extra, range: lastCharRange)
    }
  }

  /// Ensures TextKit 2 layout through `endUTF16Offset` on `NSTextLayoutManager`.
  private func ensureTextLayout(in textView: UITextView, throughUTF16Offset endUTF16Offset: Int) {
    guard let textLayoutManager = textView.textLayoutManager else { return }
    let docRange = textLayoutManager.documentRange
    let clampedEnd = max(0, min(endUTF16Offset, textView.textStorage.length))
    if let endLocation = textLayoutManager.location(docRange.location, offsetBy: clampedEnd),
       let range = NSTextRange(location: docRange.location, end: endLocation) {
      textLayoutManager.ensureLayout(for: range)
    } else {
      textLayoutManager.ensureLayout(for: docRange)
    }
  }

  /// Positions `AutocompleteChipView` subviews over their laid-out TextKit 2 segments.
  func layoutChips(in textView: UITextView) {
    guard isEnabled, !resolvedChipRanges.isEmpty else {
      clearAllChipViews()
      return
    }
    if textView.bounds.width > 0, needsRestyleForWidth(textView.bounds.width, in: textView) {
      applyTextStyling(in: textView)
    }
    let maxChipEnd = resolvedChipRanges.reduce(0) { max($0, NSMaxRange($1.range)) }
    ensureTextLayout(in: textView, throughUTF16Offset: maxChipEnd)
    let maxTextWidth = maxTextWidth(in: textView)
    var seen: Set<UUID> = []

    for entry in resolvedChipRanges {
      let id = entry.chip.id
      seen.insert(id)
      let chipView: AutocompleteChipView
      if let existing = chipViews[id] {
        existing.configure(with: entry.chip)
        chipView = existing
      } else {
        let created = AutocompleteChipView(chip: entry.chip)
        created.onActivate = { [weak self] chipID in
          self?.onDeleteChip?(chipID)
        }
        textView.addSubview(created)
        chipViews[id] = created
        chipView = created
      }

      let rect = chipRect(for: entry, in: textView, maxTextWidth: maxTextWidth)
      chipView.frame = rect
      let inFlight = motionController?.isChipHidden(id) == true
      chipView.alpha = inFlight ? 0 : 1
      chipView.isHidden = rect.isEmpty
    }

    for (id, view) in chipViews where !seen.contains(id) {
      view.removeFromSuperview()
      chipViews.removeValue(forKey: id)
    }
  }

  /// Returns the chip's frame in `textView` coordinates using TextKit 2 segments.
  func chipRect(
    for entry: (chip: ComposerAutocompleteChip, range: NSRange),
    in textView: UITextView,
    maxTextWidth: CGFloat
  ) -> CGRect {
    guard entry.range.length > 0,
          NSMaxRange(entry.range) <= textView.textStorage.length,
          let textLayoutManager = textView.textLayoutManager
    else { return .zero }
    let docStart = textLayoutManager.documentRange.location
    guard let start = textLayoutManager.location(docStart, offsetBy: entry.range.location),
          let end = textLayoutManager.location(start, offsetBy: entry.range.length),
          let textRange = NSTextRange(location: start, end: end)
    else { return .zero }

    var bounding = CGRect.null
    textLayoutManager.enumerateTextSegments(
      in: textRange,
      type: .standard,
      options: [.rangeNotRequired]
    ) { _, segmentFrame, _, _ in
      guard !segmentFrame.isNull, !segmentFrame.isInfinite else { return true }
      bounding = bounding.isNull ? segmentFrame : bounding.union(segmentFrame)
      return true
    }
    guard !bounding.isNull, !bounding.isEmpty else { return .zero }

    bounding.origin.x += textView.textContainerInset.left
    bounding.origin.y += textView.textContainerInset.top
    let width = AutocompleteChipMetrics.width(
      for: entry.chip.item.title,
      maxWidth: maxTextWidth,
      traitCollection: textView.traitCollection
    )
    let height = AutocompleteChipMetrics.scaledHeight(for: textView.traitCollection)
    let y = bounding.midY - height / 2
    let minX = textView.textContainerInset.left + textView.textContainer.lineFragmentPadding
    let maxX = max(
      minX,
      textView.bounds.width - textView.textContainerInset.right - textView.textContainer.lineFragmentPadding - width
    )
    let clampedX = min(max(minX, bounding.minX), maxX)
    let scale = max(textView.traitCollection.displayScale, 1)
    return AutocompleteSimulation.snapRectEdges(
      CGRect(x: clampedX, y: y, width: width, height: height),
      scale: scale
    )
  }

  /// Returns the chip's slot rect in window coordinates for chip flight landing.
  func chipSlotInWindow(chipID: UUID) -> CGRect? {
    guard let textView, textView.window != nil else { return nil }
    let text = textView.text ?? ""
    let ranges = AutocompleteTrigger.resolvedChipRanges(in: text, chips: chips)
    guard let entry = ranges.first(where: { $0.chip.id == chipID }) else { return nil }
    if !resolvedChipRanges.elementsEqual(ranges, by: { $0.chip.id == $1.chip.id && $0.range == $1.range })
      || (textView.bounds.width > 0 && needsRestyleForWidth(textView.bounds.width, in: textView)) {
      applyTextStyling(in: textView)
    }
    ensureTextLayout(in: textView, throughUTF16Offset: NSMaxRange(entry.range))
    let localRect = chipRect(for: entry, in: textView, maxTextWidth: maxTextWidth(in: textView))
    guard !localRect.isEmpty else { return nil }
    return textView.convert(localRect, to: nil)
  }

  /// Intercepts Return, Tab, and single-character Backspace over inline chips before `UITextView` mutates text.
  func shouldChangeText(
    in textView: UITextView,
    range: NSRange,
    replacementText text: String
  ) -> Bool {
    guard isEnabled else { return true }
    if isOpen, hasSelectableRow, text == "\n" || text == "\r" || text == "\t" {
      onConfirmSelection?()
      return false
    }
    // Single-character backspace at or inside an inline chip deletes the whole chip at once;
    // wider ranges delete normally and prune chips in `draftChanged`.
    if text.isEmpty, range.length == 1, !resolvedChipRanges.isEmpty {
      for entry in resolvedChipRanges {
        let intersection = NSIntersectionRange(range, entry.range)
        if intersection.length > 0 && range != entry.range {
          onDeleteChip?(entry.chip.id)
          return false
        }
      }
    }
    return true
  }

  var keyCommands: [UIKeyCommand] {
    guard isEnabled, isOpen else { return [] }
    let make = { (input: String, action: Selector) -> UIKeyCommand in
      let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
      command.wantsPriorityOverSystemBehavior = true
      return command
    }
    let navigation = [
      make(UIKeyCommand.inputUpArrow, #selector(ImagePasteTextView.autocompleteMoveUp)),
      make(UIKeyCommand.inputDownArrow, #selector(ImagePasteTextView.autocompleteMoveDown)),
      make(UIKeyCommand.inputEscape, #selector(ImagePasteTextView.autocompleteDismiss)),
    ]
    guard hasSelectableRow else { return navigation }
    return navigation + [
      make("\t", #selector(ImagePasteTextView.autocompleteConfirm)),
      make("\r", #selector(ImagePasteTextView.autocompleteConfirm)),
    ]
  }

  // MARK: - NSTextLayoutManagerDelegate

  @objc(textLayoutManager:shouldBreakLineBeforeLocation:hyphenating:)
  nonisolated func textLayoutManager(
    _ textLayoutManager: NSTextLayoutManager,
    shouldBreakLineBefore location: any NSTextLocation,
    hyphenating: Bool
  ) -> Bool {
    guard Thread.isMainThread else { return true }
    let ranges = MainActor.assumeIsolated { chipBreakRanges }
    guard !ranges.isEmpty else { return true }
    let charIndex = textLayoutManager.offset(from: textLayoutManager.documentRange.location, to: location)
    guard charIndex != NSNotFound else { return true }
    return !ranges.contains { charIndex > $0.location && charIndex < NSMaxRange($0) }
  }
}
