import CoreGraphics
import Foundation
import RuneMermaidKit
import UIKit

nonisolated extension RuneMermaidColor {
  var uiColor: UIColor {
    UIColor(cgColor: cgColor)
  }

  func withAlpha(_ alpha: Double) -> RuneMermaidColor {
    RuneMermaidColor(r: r, g: g, b: b, a: max(0, min(1, alpha)))
  }
}

/// Per-piece animation state evaluated for one frame during streaming or settle.
nonisolated struct NativeMermaidPieceState: Equatable, Sendable {
  var offset: CGSize = .zero
  var alpha: CGFloat = 1
  var scale: CGFloat = 1
  var edgeProgress: CGFloat = 1
  var labelAlpha: CGFloat = 1

  static let identity = Self()
}

/// Pure CoreGraphics painter, polyline trimmer, and vector PDF / raster exporter
/// for `RuneMermaidScene`. Safe to call from any thread.
nonisolated enum NativeMermaidDrawing {
  static let titleGap: CGFloat = 12
  static let titleFontSize: CGFloat = 14

  struct TitleLayout {
    let attributed: NSAttributedString
    let size: CGSize
    let totalHeight: CGFloat
  }

  /// Measured title block above the diagram, matching Rune Desktop's title layout.
  private static func titleLayout(
    title: String?,
    maxWidth: CGFloat,
    dark: Bool = true
  ) -> TitleLayout? {
    guard let raw = title?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return nil
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    let color: UIColor = dark
      ? UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1)
      : UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1)
    let font = UIFont.systemFont(ofSize: titleFontSize, weight: .semibold)
    let attributed = NSAttributedString(
      string: raw,
      attributes: [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: paragraph,
      ]
    )
    let rect = attributed.boundingRect(
      with: CGSize(width: max(maxWidth, 64), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      context: nil
    )
    let size = CGSize(width: ceil(rect.width), height: ceil(rect.height))
    return TitleLayout(attributed: attributed, size: size, totalHeight: size.height + titleGap)
  }

  /// Natural unscaled card size in points, including `scene.cardPad` on each side and optional title.
  static func naturalCardSize(for scene: RuneMermaidScene) -> CGSize {
    let pad = max(scene.cardPad, 0)
    let title = titleLayout(title: scene.title, maxWidth: max(scene.width, 200))
    let contentWidth = max(scene.width, title?.size.width ?? 0)
    let contentHeight = scene.height + (title?.totalHeight ?? 0)
    return CGSize(
      width: ceil(max(contentWidth + 2 * pad, 1)),
      height: ceil(max(contentHeight + 2 * pad, 1))
    )
  }

  /// Aspect-fitted bounds inside `cardSize` matching `viewerImage`'s aspect so full-screen
  /// open/close flights never magnify or crop narrow or height-capped diagrams.
  static func zoomSourceSize(for scene: RuneMermaidScene, in cardSize: CGSize) -> CGSize {
    let natural = naturalCardSize(for: scene)
    guard natural.width > 0, natural.height > 0, cardSize.width > 0, cardSize.height > 0 else {
      return cardSize
    }
    let scale = min(1, cardSize.width / natural.width, cardSize.height / natural.height)
    return CGSize(width: (natural.width * scale).rounded(), height: (natural.height * scale).rounded())
  }

  /// Aspect-fitted card height for a transcript card of `availableWidth`, capped at `maxHeight`.
  /// While streaming, projects Rust's monotonic `fittedHeight` onto the iOS `fitScale` so wide
  /// diagrams never over-allocate dead void or snap shorter when the fence closes.
  static func cardHeight(
    for scene: RuneMermaidScene,
    availableWidth: CGFloat,
    maxHeight: CGFloat,
    isStreaming: Bool = false
  ) -> CGFloat {
    cardHeight(
      width: scene.width,
      height: scene.height,
      cardPad: scene.cardPad,
      title: scene.title,
      availableWidth: availableWidth,
      maxHeight: maxHeight,
      fittedHeight: scene.fittedHeight,
      sceneScale: scene.scale,
      isStreaming: isStreaming
    )
  }

  /// Canonical card-height formula shared by both live scenes and pre-warmed geometry so
  /// frame-1 pre-warmed height matches frame-2 rendered height identically.
  static func cardHeight(
    width: CGFloat,
    height: CGFloat,
    cardPad: CGFloat,
    title: String?,
    availableWidth: CGFloat,
    maxHeight: CGFloat,
    fittedHeight: CGFloat? = nil,
    sceneScale: CGFloat = 1,
    isStreaming: Bool = false
  ) -> CGFloat {
    guard availableWidth > 0, width > 0, height > 0 else {
      return MermaidDiagramCard.placeholderHeight
    }
    let pad = max(cardPad, 0)
    let innerWidth = max(availableWidth - 2 * pad, 1)
    let titleHeight = titleLayout(title: title, maxWidth: innerWidth)?.totalHeight ?? 0
    let fitScale = min(1, innerWidth / width)
    let scaledHeight = height * fitScale
    let contentHeight: CGFloat
    if isStreaming, let fittedHeight, sceneScale > 0 {
      let steadyUnscaledHeight = fittedHeight / sceneScale
      contentHeight = max(scaledHeight, steadyUnscaledHeight * fitScale)
    } else {
      contentHeight = scaledHeight
    }
    let rawHeight = ceil(contentHeight + titleHeight + 2 * pad)
    return min(maxHeight, max(44, rawHeight))
  }

  /// Total arc length of a polyline (closing back to the first point when `closed` is `true`).
  static func polylineLength(_ points: [CGPoint], closed: Bool) -> CGFloat {
    guard points.count >= 2 else { return 0 }
    let segmentCount = closed ? points.count : points.count - 1
    var total: CGFloat = 0
    for i in 0..<segmentCount {
      let a = points[i]
      let b = points[(i + 1) % points.count]
      total += hypot(b.x - a.x, b.y - a.y)
    }
    return total
  }

  /// Trims a polyline to `fraction` (`0...1`) of its total arc length for smooth edge draw-on.
  static func trimPolyline(_ points: [CGPoint], closed: Bool, fraction: CGFloat) -> [CGPoint] {
    guard points.count >= 2, fraction > 0 else { return [] }
    if fraction >= 1 { return points }

    let totalLength = polylineLength(points, closed: closed)
    guard totalLength > 0 else { return points }

    let segmentCount = closed ? points.count : points.count - 1
    var remaining = totalLength * fraction
    var result: [CGPoint] = [points[0]]
    result.reserveCapacity(points.count + 1)

    for i in 0..<segmentCount {
      let a = points[i]
      let b = points[(i + 1) % points.count]
      let segLen = hypot(b.x - a.x, b.y - a.y)
      if segLen <= 0.0001 {
        continue
      }
      if remaining >= segLen {
        result.append(b)
        remaining -= segLen
        if remaining <= 0.0001 { break }
      } else {
        let t = remaining / segLen
        result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        break
      }
    }
    return result
  }

  /// Draws `scene` into a UIKit/SwiftUI top-left Y-down `CGContext`.
  /// Paints all vector ops in Pass 1 and all labels in Pass 2 on top (matching Rune Desktop)
  /// so crossing edges or arrowheads never paint over earlier pieces' text.
  static func draw(
    scene: RuneMermaidScene,
    in rect: CGRect,
    context cg: CGContext,
    dark: Bool,
    topAligned: Bool = false,
    pieceStates: [String: NativeMermaidPieceState] = [:]
  ) {
    guard rect.width > 0, rect.height > 0 else { return }

    cg.saveGState()
    defer { cg.restoreGState() }
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    cg.setFillColor(scene.surface.cgColor)
    cg.fill(rect)

    let pad = max(scene.cardPad, 0)
    let innerWidth = max(rect.width - 2 * pad, 1)
    let title = titleLayout(title: scene.title, maxWidth: innerWidth, dark: dark)
    let titleTotalHeight = title?.totalHeight ?? 0

    let innerHeight = max(rect.height - 2 * pad - titleTotalHeight, 1)
    let diagramWidth = max(scene.width, 1)
    let diagramHeight = max(scene.height, 1)
    let drawScale = min(1, innerWidth / diagramWidth, innerHeight / diagramHeight)

    let scaledW = scene.width * drawScale
    let scaledH = scene.height * drawScale

    let contentTotalH = titleTotalHeight + scaledH
    let contentTopY: CGFloat = if topAligned {
      rect.minY + pad
    } else {
      rect.minY + max(pad, (rect.height - contentTotalH) * 0.5)
    }

    if let title {
      let titleRect = CGRect(
        x: rect.minX + pad,
        y: contentTopY,
        width: innerWidth,
        height: ceil(title.size.height) + 2
      )
      UIGraphicsPushContext(cg)
      title.attributed.draw(with: titleRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      UIGraphicsPopContext()
    }

    let originX = rect.minX + (rect.width - scaledW) * 0.5
    let originY = contentTopY + titleTotalHeight

    cg.translateBy(x: originX, y: originY)
    cg.scaleBy(x: drawScale, y: drawScale)

    // Pass 1: all vector fills and strokes.
    for piece in scene.pieces {
      guard !piece.ops.isEmpty else { continue }
      let state = piece.key.isEmpty ? .identity : (pieceStates[piece.key] ?? .identity)
      guard state.alpha > 0.005 else { continue }
      drawPieceOps(piece, state: state, in: cg)
    }

    // Pass 2: all labels on top of every stroke and fill.
    for piece in scene.pieces {
      guard !piece.labels.isEmpty else { continue }
      let state = piece.key.isEmpty ? .identity : (pieceStates[piece.key] ?? .identity)
      guard state.alpha > 0.005, state.labelAlpha > 0.005 else { continue }
      drawPieceLabels(piece, state: state, codePill: scene.codePill, in: cg)
    }
  }

  /// Renders `scene` into a resolution-independent vector PDF at its natural size.
  static func renderPDF(scene: RuneMermaidScene, dark: Bool) -> (pdf: Data, size: CGSize) {
    let size = naturalCardSize(for: scene)
    let bounds = CGRect(origin: .zero, size: size)
    let renderer = UIGraphicsPDFRenderer(bounds: bounds)
    let data = renderer.pdfData { pdfContext in
      pdfContext.beginPage()
      draw(
        scene: scene,
        in: bounds,
        context: pdfContext.cgContext,
        dark: dark,
        topAligned: false
      )
    }
    return (data, size)
  }

  /// Renders `scene` to a raster `UIImage` (used for drag payloads, previews, and tests).
  static func renderImage(
    scene: RuneMermaidScene,
    dark: Bool,
    size: CGSize? = nil,
    scale: CGFloat = 2,
    pieceStates: [String: NativeMermaidPieceState] = [:]
  ) -> UIImage {
    let targetSize = size ?? naturalCardSize(for: scene)
    let safeSize = CGSize(width: max(targetSize.width, 1), height: max(targetSize.height, 1))
    let format = UIGraphicsImageRendererFormat()
    format.scale = max(scale, 1)
    format.opaque = true
    return UIGraphicsImageRenderer(size: safeSize, format: format).image { ctx in
      draw(
        scene: scene,
        in: CGRect(origin: .zero, size: safeSize),
        context: ctx.cgContext,
        dark: dark,
        topAligned: false,
        pieceStates: pieceStates
      )
    }
  }

  /// Renders a high-resolution image for `TranscriptImageViewer` backed by a vector PDF,
  /// sharing `MermaidRenderer.viewerSize`'s 4096-px side and 16-MP pixel budget.
  static func viewerImage(
    scene: RuneMermaidScene,
    dark: Bool,
    scale: CGFloat,
    screen: CGSize
  ) -> UIImage? {
    let (pdf, natural) = renderPDF(scene: scene, dark: dark)
    let safeScale = max(scale, 1)
    guard let size = MermaidRenderer.viewerSize(natural: natural, scale: safeScale, screen: screen) else {
      return nil
    }
    return MermaidRenderer.rasterize(
      pdf: pdf,
      size: size,
      scale: safeScale,
      background: scene.surface.uiColor
    )
  }

  // MARK: - Piece & Label Painting

  private static func applyPieceTransform(
    _ piece: RuneMermaidPiece,
    state: NativeMermaidPieceState,
    in cg: CGContext
  ) {
    if state.offset != .zero {
      cg.translateBy(x: state.offset.width, y: state.offset.height)
    }
    if abs(state.scale - 1) > 0.0005, !piece.bounds.isEmpty {
      let cx = piece.bounds.midX
      let cy = piece.bounds.midY
      cg.translateBy(x: cx, y: cy)
      cg.scaleBy(x: state.scale, y: state.scale)
      cg.translateBy(x: -cx, y: -cy)
    }
  }

  private static func drawPieceOps(
    _ piece: RuneMermaidPiece,
    state: NativeMermaidPieceState,
    in cg: CGContext
  ) {
    cg.saveGState()
    defer { cg.restoreGState() }

    applyPieceTransform(piece, state: state, in: cg)
    if state.alpha < 0.999 {
      cg.setAlpha(state.alpha)
    }

    let isEdgeAnimating = piece.kind == .edge && state.edgeProgress < 0.999
    // Consume edge draw-on budget sequentially across all stroke ops in the piece so
    // dashed arrows (`-->>`) draw dash-by-dash and stroked arrowheads wait for the shaft.
    var remainingStrokeLength: CGFloat = .greatestFiniteMagnitude
    if isEdgeAnimating {
      var totalStrokeLength: CGFloat = 0
      for op in piece.ops {
        if case let .stroke(points, closed, width, _, color) = op, width > 0, color.a > 0.001 {
          totalStrokeLength += polylineLength(points, closed: closed)
        }
      }
      remainingStrokeLength = totalStrokeLength * state.edgeProgress
    }

    for op in piece.ops {
      switch op {
      case let .fill(points, color):
        guard points.count >= 3, color.a > 0.001 else { continue }
        let fillColor: RuneMermaidColor
        if isEdgeAnimating {
          let headAlpha = max(0, min(1, (state.edgeProgress - 0.65) / 0.35))
          guard headAlpha > 0.005 else { continue }
          fillColor = color.withAlpha(color.a * Double(headAlpha))
        } else {
          fillColor = color
        }
        cg.beginPath()
        cg.addLines(between: points)
        cg.closePath()
        cg.setFillColor(fillColor.cgColor)
        cg.fillPath()

      case let .stroke(points, closed, width, cap, color):
        guard points.count >= 2, width > 0, color.a > 0.001 else { continue }
        let drawnPoints: [CGPoint]
        let shouldClose: Bool
        if isEdgeAnimating {
          guard remainingStrokeLength > 0.0001 else { continue }
          let segTotal = polylineLength(points, closed: closed)
          if segTotal <= 0.0001 {
            continue
          }
          if remainingStrokeLength >= segTotal {
            drawnPoints = points
            shouldClose = closed
            remainingStrokeLength -= segTotal
          } else {
            let localFraction = remainingStrokeLength / segTotal
            drawnPoints = trimPolyline(points, closed: closed, fraction: localFraction)
            shouldClose = false
            remainingStrokeLength = 0
          }
        } else {
          drawnPoints = points
          shouldClose = closed
        }
        guard drawnPoints.count >= 2 else { continue }
        cg.beginPath()
        cg.addLines(between: drawnPoints)
        if shouldClose {
          cg.closePath()
        }
        cg.setLineWidth(width)
        cg.setLineCap(cap.cgLineCap)
        cg.setLineJoin(.round)
        cg.setStrokeColor(color.cgColor)
        cg.strokePath()
      }
    }
  }

  private static func drawPieceLabels(
    _ piece: RuneMermaidPiece,
    state: NativeMermaidPieceState,
    codePill: RuneMermaidColor,
    in cg: CGContext
  ) {
    cg.saveGState()
    defer { cg.restoreGState() }

    applyPieceTransform(piece, state: state, in: cg)
    let combinedAlpha = state.alpha * state.labelAlpha
    if combinedAlpha < 0.999 {
      cg.setAlpha(combinedAlpha)
    }

    for label in piece.labels {
      drawLabel(label, codePill: codePill, in: cg)
    }
  }

  private static func drawLabel(
    _ label: RuneMermaidLabel,
    codePill: RuneMermaidColor,
    in cg: CGContext
  ) {
    guard !label.text.isEmpty, label.color.a > 0.001 else { return }

    if let bg = label.background, bg.a > 0.001 {
      let bgRect = label.frame.insetBy(dx: -3, dy: -1)
      let path = CGPath(roundedRect: bgRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
      cg.addPath(path)
      cg.setFillColor(bg.cgColor)
      cg.fillPath()
    }

    let baseFont = uiFont(
      size: label.fontSize,
      weight: label.fontWeight,
      isMono: label.isMono,
      isItalic: label.isItalic
    )
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = switch label.align {
    case .left: .left
    case .center: .center
    case .right: .right
    }
    paragraph.lineBreakMode = label.wraps ? .byWordWrapping : .byClipping

    let storage = NSTextStorage(
      string: label.text,
      attributes: [
        .font: baseFont,
        .foregroundColor: label.color.uiColor,
        .paragraphStyle: paragraph,
      ]
    )

    let utf16Length = storage.length
    var validCodeRanges: [NSRange] = []
    if !label.codeRanges.isEmpty {
      let monoFont = uiFont(
        size: max(label.fontSize * 0.92, 8),
        weight: label.fontWeight,
        isMono: true,
        isItalic: false
      )
      for range in label.codeRanges {
        let nsRange = range.nsRange
        guard nsRange.location >= 0, nsRange.length > 0, nsRange.location + nsRange.length <= utf16Length else {
          continue
        }
        storage.addAttribute(.font, value: monoFont, range: nsRange)
        validCodeRanges.append(nsRange)
      }
    }

    let layoutManager = NSLayoutManager()
    // Single-pass finite container handles both wrapped labels and explicit `\n` / `<br/>`
    // multi-line labels (which arrive with `wraps == false` when <= 200 pt wide), with slack
    // for inline monospace code runs that widen slightly beyond proportional measurement.
    let wrapSlack: CGFloat = validCodeRanges.isEmpty ? 2 : CGFloat(validCodeRanges.count * 6 + 2)
    let containerWidth: CGFloat = label.wraps
      ? max(label.size.width + wrapSlack, 1)
      : max(label.size.width + 64, 4096)
    let container = NSTextContainer(size: CGSize(width: containerWidth, height: max(label.size.height + 256, 10_000)))
    container.lineFragmentPadding = 0
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    layoutManager.ensureLayout(for: container)

    let usedRect = layoutManager.usedRect(for: container)
    let drawX: CGFloat = switch label.align {
    case .left: label.origin.x
    case .center: label.origin.x + (label.size.width - containerWidth) * 0.5
    case .right: label.origin.x + label.size.width - containerWidth
    }

    let verticalOffset = max(0, (label.size.height - usedRect.height) * 0.5)
    let drawOrigin = CGPoint(x: drawX, y: label.origin.y + verticalOffset)

    if !validCodeRanges.isEmpty, codePill.a > 0.001 {
      cg.setFillColor(codePill.cgColor)
      for range in validCodeRanges {
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        layoutManager.enumerateEnclosingRects(
          forGlyphRange: glyphRange,
          withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
          in: container
        ) { rect, _ in
          let pillRect = rect
            .offsetBy(dx: drawOrigin.x, dy: drawOrigin.y)
            .insetBy(dx: -2, dy: -0.5)
          guard pillRect.width > 0, pillRect.height > 0 else { return }
          let path = CGPath(roundedRect: pillRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
          cg.addPath(path)
          cg.fillPath()
        }
      }
    }

    let glyphRange = layoutManager.glyphRange(for: container)
    UIGraphicsPushContext(cg)
    layoutManager.drawGlyphs(forGlyphRange: glyphRange, at: drawOrigin)
    UIGraphicsPopContext()
  }

  private static func uiFont(size: CGFloat, weight: CGFloat, isMono: Bool, isItalic: Bool) -> UIFont {
    let uiWeight: UIFont.Weight = switch weight {
    case ..<250: .thin
    case ..<350: .light
    case ..<450: .regular
    case ..<550: .medium
    case ..<650: .semibold
    case ..<750: .bold
    case ..<850: .heavy
    default: .black
    }
    let safeSize = max(size, 6)
    if isMono {
      return UIFont.monospacedSystemFont(ofSize: safeSize, weight: uiWeight)
    }
    let base = UIFont.systemFont(ofSize: safeSize, weight: uiWeight)
    guard isItalic else { return base }
    if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
      return UIFont(descriptor: descriptor, size: safeSize)
    }
    return UIFont.italicSystemFont(ofSize: safeSize)
  }
}