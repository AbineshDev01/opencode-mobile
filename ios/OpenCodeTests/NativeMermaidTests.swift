import ComposableArchitecture
import CoreGraphics
import Foundation
import RuneMermaidKit
import Testing
import UIKit
@testable import OpenCode

struct NativeMermaidTests {
  private static let kitSlackbotSequence = """
    sequenceDiagram
      participant User as Slack User
      participant Bot as SLACKBOT
      participant Host as OpenCode Host
      participant Opt as Optional MCP (1 of 16)

      User->>Bot: @bot deploy staging
      Bot->>Host: POST /session/prompt
      rect rgb(220,245,220)
        Host->>Opt: tools/list -> JSON-RPC error -> sleep 5s -> retry fails
        Opt-->>Host: timeout
      end
      Host-->>Bot: Done!
      Bot-->>User: Deployed rev 42
    """

  // MARK: - Experimental Toggle

  @Test @MainActor func nativeMermaidToggleDefaultsOffAndRespectsAppStore() {
    let defaults = UserDefaults(suiteName: "native-mermaid-\(UUID().uuidString)")!
    withDependencies {
      $0.defaultAppStorage = defaults
    } operation: {
      #expect(ExperimentalFeature.nativeMermaid.group == .transcript)
      #expect(ExperimentalFeature.nativeMermaid.title == "Native Mermaid")
      #expect(ExperimentalFeatures.testValue(.nativeMermaid) == false)
      #expect(ExperimentalFeatures.liveValue(.nativeMermaid) == false)

      @Shared(.experimental(.nativeMermaid)) var enabled
      #expect(enabled == false)
      $enabled.withLock { $0 = true }
      #expect(defaults.bool(forKey: "experimental-native-mermaid"))

      #if APP_STORE
      #expect(ExperimentalFeature.nativeMermaid.isActive(true) == false)
      #expect(ExperimentalFeatures.liveValue(.nativeMermaid) == false)
      #else
      #expect(ExperimentalFeature.nativeMermaid.isActive(true) == true)
      #expect(ExperimentalFeatures.liveValue(.nativeMermaid) == true)
      #endif
    }
  }

  // MARK: - Streaming Markdown Open-Fence Support

  @Test func openMermaidFenceStaysCodeWhenNativeMermaidIsOff() {
    let openFence = "Intro\n\n```mermaid\nflowchart TD\n  A[Start] --> B[Parse]\n  B --> C"
    let blocks = OpenCodeMarkdownBlock.blocks(from: openFence, inlineCache: nil, nativeMermaid: false)
    #expect(blocks.count == 2)
    guard case let .code(code) = blocks[1].kind else {
      Issue.record("Expected .code when Native Mermaid is off")
      return
    }
    #expect(code.language == "mermaid")

    let closedFence = openFence + "[Done]\n```"
    let closedBlocks = OpenCodeMarkdownBlock.blocks(from: closedFence, inlineCache: nil, nativeMermaid: false)
    #expect(closedBlocks.count == 2)
    guard case .mermaid = closedBlocks[1].kind else {
      Issue.record("Expected .mermaid when fence closes")
      return
    }
  }

  @Test func openMermaidFenceStreamsCompleteLinesAndKeepsStableIDOnClose() {
    let headerOnly = "Intro\n\n```mermaid\nflowchart TD\n"
    let headerBlocks = OpenCodeMarkdownBlock.blocks(from: headerOnly, inlineCache: nil, nativeMermaid: true)
    #expect(headerBlocks.count == 2)
    if case .code = headerBlocks[1].kind {
      // Expected: no drawable pieces yet, stays code.
    } else {
      Issue.record("Header-only open fence should stay .code until a drawable line completes")
    }

    let partialFirstEdge = "Intro\n\n```mermaid\nflowchart TD\n  A[Start] --> B[Parse]"
    let partialBlocks = OpenCodeMarkdownBlock.blocks(from: partialFirstEdge, inlineCache: nil, nativeMermaid: true)
    if case .code = partialBlocks[1].kind {
      // Expected: incomplete line without trailing newline stays code.
    } else {
      Issue.record("Incomplete first edge line should stay .code")
    }

    let step1 = "Intro\n\n```mermaid\nflowchart TD\n  A[Start] --> B[Parse]\n  B --> C"
    let blocks1 = OpenCodeMarkdownBlock.blocks(from: step1, inlineCache: nil, nativeMermaid: true)
    #expect(blocks1.count == 2)
    guard case let .streamingMermaid(prefix1) = blocks1[1].kind else {
      Issue.record("Expected .streamingMermaid once a complete drawable line arrives")
      return
    }
    #expect(prefix1 == "flowchart TD\n  A[Start] --> B[Parse]")
    #expect(blocks1[1].kind.isStreamingMermaid)

    let step2 = "Intro\n\n```mermaid\nflowchart TD\n  A[Start] --> B[Parse]\n  B --> C{Valid?}\n  C -->|Ye"
    let blocks2 = OpenCodeMarkdownBlock.blocks(from: step2, inlineCache: nil, nativeMermaid: true)
    #expect(blocks2.count == 2)
    #expect(blocks2[1].id == blocks1[1].id, "Block ID must remain stable across streaming lines")
    guard case let .streamingMermaid(prefix2) = blocks2[1].kind else {
      Issue.record("Expected .streamingMermaid on step 2")
      return
    }
    #expect(prefix2 == "flowchart TD\n  A[Start] --> B[Parse]\n  B --> C{Valid?}")

    let closed = "Intro\n\n```mermaid\nflowchart TD\n  A[Start] --> B[Parse]\n  B --> C{Valid?}\n  C -->|Yes| D[Done]\n```"
    let blocksClosed = OpenCodeMarkdownBlock.blocks(from: closed, inlineCache: nil, nativeMermaid: true)
    #expect(blocksClosed.count == 2)
    #expect(blocksClosed[1].id == blocks1[1].id, "Block ID must remain stable on open→closed transition")
    guard case let .mermaid(finalSource) = blocksClosed[1].kind else {
      Issue.record("Expected .mermaid once fence closes")
      return
    }
    #expect(!blocksClosed[1].kind.isStreamingMermaid)
    #expect(finalSource == "flowchart TD\n  A[Start] --> B[Parse]\n  B --> C{Valid?}\n  C -->|Yes| D[Done]")
  }

  @Test func markdownStreamAndDependenciesStreamNativeMermaidWithoutRunningPele() async {
    let tag = String(UUID().uuidString.prefix(8))
    let open = "```mermaid\nflowchart TD\n  A\(tag)[One] --> B\(tag)[Two]\n  B\(tag) --> C"
    let closed = "```mermaid\nflowchart TD\n  A\(tag)[One] --> B\(tag)[Two]\n  B\(tag) --> C\(tag)[Three]\n```"

    let peleBefore = MermaidLayout.runCount
    let (streamed, settled) = await Task.detached {
      withDependencies {
        $0.experimentalFeatures = .enabling([.nativeMermaid])
      } operation: {
        var stream = MarkdownStream(inlineCache: nil)
        let first = stream.update(open, streaming: true)
        let done = stream.update(closed, streaming: false)
        return (first, done)
      }
    }.value
    let peleAfter = MermaidLayout.runCount

    #expect(peleAfter == peleBefore, "Native Mermaid must never invoke Pele / JavaScriptCore")
    guard case let .streamingMermaid(streamingSource) = streamed.first?.kind else {
      Issue.record("Expected MarkdownStream to emit .streamingMermaid")
      return
    }
    #expect(streamingSource == "flowchart TD\n  A\(tag)[One] --> B\(tag)[Two]")

    guard case let .mermaid(settledSource) = settled.first?.kind else {
      Issue.record("Expected MarkdownStream to emit .mermaid on close")
      return
    }
    #expect(settled.first?.id == streamed.first?.id)
    let warm = NativeMermaidCache.warmGeometry(source: settledSource)
    #expect(warm != nil, "Closed native Mermaid warms off-main")
    // Memory warning drops heavy scenes while keeping warm layout geometry so scrolled rows never jump.
    NativeMermaidCache.purge(keepSummaries: true)
    #expect(NativeMermaidCache.warmGeometry(source: settledSource) == warm)
  }

  @Test func crlfMermaidFencesStreamAndCloseCleanly() {
    let open = "Intro\r\n\r\n```mermaid\r\nflowchart TD\r\n  A[Start] --> B[End]\r\n  B --> C"
    let blocks = OpenCodeMarkdownBlock.blocks(from: open, inlineCache: nil, nativeMermaid: true)
    #expect(blocks.count == 2)
    guard case let .streamingMermaid(prefix) = blocks[1].kind else {
      Issue.record("Expected CRLF open mermaid fence to stream")
      return
    }
    #expect(prefix == "flowchart TD\r\n  A[Start] --> B[End]")

    let closed = open + "[Done]\r\n```"
    let closedBlocks = OpenCodeMarkdownBlock.blocks(from: closed, inlineCache: nil, nativeMermaid: true)
    guard case .mermaid = closedBlocks[1].kind else {
      Issue.record("Expected CRLF closed mermaid fence to parse as .mermaid")
      return
    }
    #expect(closedBlocks[1].id == blocks[1].id)
  }

  @Test func wideStreamingCardHeightMatchesSettledHeightAndWarmGeometry() {
    let scene = RuneMermaidEngine.render(
      source: Self.kitSlackbotSequence,
      dark: true,
      maxWidth: 360,
      mode: .still,
      streamID: 0
    )
    #expect(scene != nil)
    guard let scene else { return }

    let streamingH = NativeMermaidDrawing.cardHeight(
      for: scene,
      availableWidth: 360,
      maxHeight: MermaidDiagramCard.maxHeight,
      isStreaming: true
    )
    let settledH = NativeMermaidDrawing.cardHeight(
      for: scene,
      availableWidth: 360,
      maxHeight: MermaidDiagramCard.maxHeight,
      isStreaming: false
    )
    #expect(abs(streamingH - settledH) < 0.5, "Wide streaming diagram must not inflate above settled fitScale height")

    let warmH = NativeMermaidDrawing.cardHeight(
      width: scene.width,
      height: scene.height,
      cardPad: scene.cardPad,
      title: scene.title,
      availableWidth: 360,
      maxHeight: MermaidDiagramCard.maxHeight,
      isStreaming: false
    )
    #expect(abs(warmH - settledH) < 0.5, "Pre-warmed geometry height must match rendered cardHeight exactly")
  }

  // MARK: - CoreGraphics Drawing & Vector PDF

  @Test func trimPolylineInterpolatesOpenAndClosedPathsByArcLength() {
    let open = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]
    #expect(NativeMermaidDrawing.trimPolyline(open, closed: false, fraction: 0).isEmpty)
    #expect(NativeMermaidDrawing.trimPolyline(open, closed: false, fraction: 1) == open)

    let halfOpen = NativeMermaidDrawing.trimPolyline(open, closed: false, fraction: 0.5)
    #expect(halfOpen.count == 2)
    #expect(abs(halfOpen[1].x - 100) < 0.01 && abs(halfOpen[1].y) < 0.01)

    let threeQuartersOpen = NativeMermaidDrawing.trimPolyline(open, closed: false, fraction: 0.75)
    #expect(threeQuartersOpen.count == 3)
    #expect(abs(threeQuartersOpen[2].x - 100) < 0.01 && abs(threeQuartersOpen[2].y - 50) < 0.01)

    let square = [
      CGPoint(x: 0, y: 0),
      CGPoint(x: 10, y: 0),
      CGPoint(x: 10, y: 10),
      CGPoint(x: 0, y: 10),
    ]
    let halfClosed = NativeMermaidDrawing.trimPolyline(square, closed: true, fraction: 0.5)
    #expect(halfClosed.count == 3)
    #expect(abs(halfClosed.last!.x - 10) < 0.01 && abs(halfClosed.last!.y - 10) < 0.01)

    let sevenEighthsClosed = NativeMermaidDrawing.trimPolyline(square, closed: true, fraction: 0.875)
    #expect(abs(sevenEighthsClosed.last!.x) < 0.01 && abs(sevenEighthsClosed.last!.y - 5) < 0.01)
  }

  @Test func rendersKitsSlackbotDiagramInDarkModeWithHarmoniousOklabRectAndVectorPDF() {
    let scene = RuneMermaidEngine.render(source: Self.kitSlackbotSequence, dark: true, maxWidth: 390)
    #expect(scene != nil)
    guard let scene else { return }

    let (pdf, pdfSize) = NativeMermaidDrawing.renderPDF(scene: scene, dark: true)
    #expect(pdfSize.width > 100 && pdfSize.height > 100)
    #expect(Self.pdfHasNonEmptyPage(pdf))

    let image = NativeMermaidDrawing.renderImage(scene: scene, dark: true, scale: 2)
    #expect(image.size.width > 100 && image.size.height > 100)
    #expect(Self.hasNonUniformPixels(image), "Rendered diagram must not be blank")

    let viewer = NativeMermaidDrawing.viewerImage(
      scene: scene,
      dark: true,
      scale: 2,
      screen: CGSize(width: 390, height: 844)
    )
    #expect(viewer != nil)

    // Verify pixels inside the OKLab-adapted `rect rgb(220,245,220)` band stay dark-harmonious
    // (never blinding neon pastel green > 0.65 luminance).
    let rectPiece = scene.pieces.first { piece in
      piece.kind == .frame && piece.ops.contains { op in
        if case let .fill(_, color) = op, abs(color.a - 0.55) < 0.02 { return true }
        return false
      }
    }
    #expect(rectPiece != nil)
    if let rectPiece, let cgImage = image.cgImage {
      let pad = scene.cardPad
      let sampleRect = CGRect(
        x: (rectPiece.bounds.minX + pad + 6) * image.scale,
        y: (rectPiece.bounds.minY + pad + 6) * image.scale,
        width: max((rectPiece.bounds.width - 12) * image.scale, 4),
        height: max((rectPiece.bounds.height - 12) * image.scale, 4)
      )
      let avgLum = Self.luminanceStats(in: cgImage, rect: sampleRect)?.average
      #expect(avgLum != nil)
      if let avgLum {
        #expect(avgLum < 0.40, "Dark-mode rect rgb(220,245,220) must stay dark-harmonious (got luminance \(avgLum))")
        #expect(avgLum > 0.02, "Dark-mode rect must still be visible above pure black")
      }
    }
  }

  @Test func rendersFlowchartAndTitledChartInLightAndDarkModes() {
    let flowchart = """
      flowchart TD
        A[Start] --> B{Check `token`}
        B -->|Valid| C[Render]
        B -->|Invalid| D[Fallback]
      """
    for dark in [false, true] {
      let scene = RuneMermaidEngine.render(source: flowchart, dark: dark, maxWidth: 360)
      #expect(scene != nil)
      guard let scene else { continue }
      let (pdf, size) = NativeMermaidDrawing.renderPDF(scene: scene, dark: dark)
      #expect(size.width > 80 && size.height > 80)
      #expect(Self.pdfHasNonEmptyPage(pdf))
      let img = NativeMermaidDrawing.renderImage(scene: scene, dark: dark, scale: 2)
      #expect(Self.hasNonUniformPixels(img))
    }

    let pie = """
      pie
        title Engine Split
        "Rust" : 80
        "Swift" : 20
      """
    let pieScene = RuneMermaidEngine.render(source: pie, dark: true, maxWidth: 360)
    #expect(pieScene?.title == "Engine Split")
    if let pieScene {
      let natural = NativeMermaidDrawing.naturalCardSize(for: pieScene)
      #expect(natural.height > pieScene.height + pieScene.cardPad * 2)
      let (pdf, _) = NativeMermaidDrawing.renderPDF(scene: pieScene, dark: true)
      #expect(Self.pdfHasNonEmptyPage(pdf))
    }
  }

  @Test func rendersMultiLineBrLabelsWithoutTruncatingSecondLine() {
    let source = """
      flowchart TD
        A["Top Line<br/>Bottom Line"] --> B["Second<br/>Node"]
      """
    let scene = RuneMermaidEngine.render(source: source, dark: true, maxWidth: 360)
    #expect(scene != nil)
    guard let scene else { return }

    let nodeA = scene.pieces.first { $0.key == "n:A" }
    let labelA = nodeA?.labels.first { $0.text.contains("\n") }
    #expect(labelA != nil)
    guard let labelA, let cgImage = NativeMermaidDrawing.renderImage(scene: scene, dark: true, scale: 2).cgImage else {
      return
    }
    let scale: CGFloat = 2
    let pad = scene.cardPad
    let upperRect = CGRect(
      x: (labelA.origin.x + pad) * scale,
      y: (labelA.origin.y + pad) * scale,
      width: max(labelA.size.width * scale, 4),
      height: max(labelA.size.height * 0.5 * scale, 4)
    )
    let lowerRect = CGRect(
      x: (labelA.origin.x + pad) * scale,
      y: (labelA.origin.y + labelA.size.height * 0.5 + pad) * scale,
      width: max(labelA.size.width * scale, 4),
      height: max(labelA.size.height * 0.5 * scale, 4)
    )
    let upperMax = Self.luminanceStats(in: cgImage, rect: upperRect)?.max ?? 0
    let lowerMax = Self.luminanceStats(in: cgImage, rect: lowerRect)?.max ?? 0
    #expect(upperMax > 0.4, "Upper line glyphs should render brightly in dark mode")
    #expect(lowerMax > 0.4, "Lower line glyphs of a <br/> label must not be truncated")
  }

  @Test func streamablePrefixCachesFirstPromotionAndPeelsDeepTransientTail() {
    let tag = String(UUID().uuidString.prefix(8))
    let base = "flowchart TD\n  A\(tag)[Start] --> B\(tag)[Parse]"
    #expect(NativeMermaidCache.streamablePrefix(for: base) == base)
    #expect(NativeMermaidCache.warmGeometry(source: base) != nil, "First promotion caches geometry for frame 1")

    // Add 10 consecutive unparseable lines; prefix should peel back to `base` instead of dropping to nil.
    let unparseableTail = (0..<10).map { "  %%% broken --> --> \($0)" }.joined(separator: "\n")
    let withBrokenTail = base + "\n" + unparseableTail
    let resolved = NativeMermaidCache.streamablePrefix(for: withBrokenTail)
    #expect(resolved != nil, "Streamable fence must not demote back to raw code on transient lines")
  }

  // MARK: - Semantic Streaming Animator

  @Test @MainActor func animatorGlidesExistingNodesFadesNewNodesDrawsEdgesAndSettlesToIdle() {
    let animator = NativeMermaidAnimator()
    let t0: TimeInterval = 100.0

    let step1: [NativeMermaidAnimator.PieceSnapshot] = [
      .init(key: "n:A", kind: .node, origin: CGPoint(x: 10, y: 10)),
    ]

    // Initial non-animated (still history diagram) snaps immediately.
    animator.update(pieces: step1, animated: false, now: t0)
    #expect(!animator.isAnimating)
    #expect(animator.evaluate(at: t0).isEmpty)

    // Streaming update: n:A shifts right by 20 pt; n:B, e:A>B, and g:sub arrive new.
    let step2: [NativeMermaidAnimator.PieceSnapshot] = [
      .init(key: "n:A", kind: .node, origin: CGPoint(x: 30, y: 10)),
      .init(key: "n:B", kind: .node, origin: CGPoint(x: 30, y: 90)),
      .init(key: "e:A>B", kind: .edge, origin: CGPoint(x: 30, y: 50)),
      .init(key: "g:sub", kind: .frame, origin: CGPoint(x: 0, y: 0)),
    ]
    animator.update(pieces: step2, animated: true, now: t0)
    #expect(animator.isAnimating)

    // Right at t0: n:A starts offset by (-20, 0) from its new origin; new pieces start from 0.
    let atStart = animator.evaluate(at: t0)
    #expect(abs((atStart["n:A"]?.offset.width ?? 0) - (-20)) < 0.01)
    #expect(abs((atStart["n:B"]?.alpha ?? 1) - 0) < 0.01)
    #expect(abs((atStart["n:B"]?.scale ?? 1) - NativeMermaidAnimator.nodeInitialScale) < 0.001)
    #expect(abs((atStart["e:A>B"]?.edgeProgress ?? 1) - 0) < 0.01)
    #expect(abs((atStart["e:A>B"]?.labelAlpha ?? 1) - 0) < 0.01)
    #expect(abs((atStart["g:sub"]?.alpha ?? 1) - 0) < 0.01)

    // At t0 + 0.08s (before edge label delay 0.10s): edge is drawing on, label still at 0.
    let early = animator.evaluate(at: t0 + 0.08)
    #expect((early["e:A>B"]?.edgeProgress ?? 0) > 0.2)
    #expect((early["e:A>B"]?.edgeProgress ?? 1) < 1.0)
    #expect(abs((early["e:A>B"]?.labelAlpha ?? 1) - 0) < 0.01)
    #expect((early["n:A"]?.offset.width ?? -20) > -20 && (early["n:A"]?.offset.width ?? 0) < 0)
    #expect((early["n:B"]?.alpha ?? 0) > 0 && (early["n:B"]?.scale ?? 0) > NativeMermaidAnimator.nodeInitialScale)

    // At t0 + 0.19s (after edge label delay): label is fading in.
    let mid = animator.evaluate(at: t0 + 0.19)
    #expect((mid["e:A>B"]?.labelAlpha ?? 0) > 0.2 && (mid["e:A>B"]?.labelAlpha ?? 1) < 1.0)

    // Past all durations: every track finishes and animator settles to idle (0% CPU).
    let settled = animator.evaluate(at: t0 + 0.5)
    #expect(settled.isEmpty)
    #expect(!animator.isAnimating)

    // Reduce Motion (`animated: false`) snaps immediately even when pieces move or arrive.
    let step3: [NativeMermaidAnimator.PieceSnapshot] = [
      .init(key: "n:A", kind: .node, origin: CGPoint(x: 60, y: 10)),
      .init(key: "n:C", kind: .node, origin: CGPoint(x: 60, y: 160)),
    ]
    animator.update(pieces: step3, animated: false, now: t0 + 1.0)
    #expect(!animator.isAnimating)
    #expect(animator.evaluate(at: t0 + 1.0).isEmpty)

    // Stationary piece while gliding must not reset its glide deadline, and settling onto
    // visualOrigin must clear stale glide instead of jumping backward.
    let glideAnimator = NativeMermaidAnimator()
    glideAnimator.update(
      pieces: [.init(key: "n:A", kind: .node, origin: CGPoint(x: 10, y: 0))],
      animated: false,
      now: t0
    )
    glideAnimator.update(
      pieces: [.init(key: "n:A", kind: .node, origin: CGPoint(x: 50, y: 0))],
      animated: true,
      now: t0 + 0.1
    )
    let firstDeadline = glideAnimator.latestEndTime
    // Unrelated piece arrives while n:A's layout origin is unchanged: n:A's glide must not reset.
    glideAnimator.update(
      pieces: [
        .init(key: "n:A", kind: .node, origin: CGPoint(x: 50, y: 0)),
        .init(key: "n:X", kind: .node, origin: CGPoint(x: 50, y: 80)),
      ],
      animated: true,
      now: t0 + 0.2
    )
    let midOffset = glideAnimator.evaluate(at: t0 + 0.2)["n:A"]?.offset.width ?? 0
    #expect(firstDeadline != nil)
    #expect(midOffset < 0)
    // Settle places n:A right at its current visual x (50 + midOffset): stale glide must clear.
    let visualX = 50 + midOffset
    glideAnimator.update(
      pieces: [.init(key: "n:A", kind: .node, origin: CGPoint(x: visualX, y: 0))],
      animated: true,
      now: t0 + 0.2
    )
    #expect(glideAnimator.evaluate(at: t0 + 0.201)["n:A"] == nil, "Stale glide must clear when target lands at visualOrigin")

    // Real RuneMermaidEngine streaming scene transition drives the animator end-to-end.
    if let live1 = RuneMermaidEngine.render(source: "flowchart TD\n  A[One] --> B[Two]", dark: true, maxWidth: 360),
       let live2 = RuneMermaidEngine.render(source: "flowchart TD\n  A[One] --> B[Two]\n  B --> C[Three]", dark: true, maxWidth: 360) {
      let liveAnimator = NativeMermaidAnimator()
      liveAnimator.update(to: live1, animated: false, now: t0)
      liveAnimator.update(to: live2, animated: true, now: t0 + 0.1)
      #expect(liveAnimator.isAnimating)
      let midLive = liveAnimator.evaluate(at: t0 + 0.15)
      #expect(midLive["n:C"] != nil)
      #expect(midLive["e:B>C"] != nil)
      #expect(liveAnimator.evaluate(at: t0 + 1.0).isEmpty)
      #expect(!liveAnimator.isAnimating)
    } else {
      Issue.record("Expected RuneMermaidEngine scenes to render")
    }
  }

  // MARK: - Helpers

  private static func pdfHasNonEmptyPage(_ data: Data) -> Bool {
    guard !data.isEmpty,
          let provider = CGDataProvider(data: data as CFData),
          let document = CGPDFDocument(provider),
          let page = document.page(at: 1)
    else { return false }
    let box = page.getBoxRect(.mediaBox)
    return box.width > 0 && box.height > 0
  }

  private static func hasNonUniformPixels(_ image: UIImage) -> Bool {
    guard let cg = image.cgImage,
          let data = cg.dataProvider?.data,
          let ptr = CFDataGetBytePtr(data)
    else { return false }
    let total = CFDataGetLength(data)
    guard total >= 8 else { return false }
    let b0 = ptr[0], b1 = ptr[1], b2 = ptr[2]
    let step = max(4, (total / 4096) & ~3)
    var i = 0
    while i + 2 < total {
      if ptr[i] != b0 || ptr[i + 1] != b1 || ptr[i + 2] != b2 {
        return true
      }
      i += step
    }
    return false
  }

  private static func luminanceStats(in cgImage: CGImage, rect: CGRect) -> (average: Double, max: Double)? {
    let bounds = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
    let clipped = rect.integral.intersection(bounds)
    guard clipped.width >= 1, clipped.height >= 1,
          let cropped = cgImage.cropping(to: clipped)
    else { return nil }
    let w = cropped.width
    let h = cropped.height
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
      data: &rgba,
      width: w,
      height: h,
      bitsPerComponent: 8,
      bytesPerRow: w * 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
    var sum = 0.0
    var peak = 0.0
    let count = w * h
    for i in 0..<count {
      let r = Double(rgba[i * 4]) / 255.0
      let g = Double(rgba[i * 4 + 1]) / 255.0
      let b = Double(rgba[i * 4 + 2]) / 255.0
      let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
      sum += lum
      peak = max(peak, lum)
    }
    return (sum / Double(count), peak)
  }
}