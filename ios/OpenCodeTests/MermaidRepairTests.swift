import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import OpenCode

struct MermaidRepairTests {
  // MARK: - Sequence Diagrams

  @Test func repairsKitsSlackbotOptionalMcpSequenceDiagram() {
    let source = """
      sequenceDiagram
        participant Host as OpenCode Host
        participant Opt as Optional MCP (1 of 16)
        Host->>Opt: tools/list -> JSON-RPC error -> sleep 5s -> retry fails
        Opt-->>Host: timeout
      """

    let repaired = MermaidRepair.repair(source)
    #expect(repaired == """
      sequenceDiagram
        participant Host as OpenCode Host
        participant p_Opt as Optional MCP (1 of 16)
        Host->>p_Opt: tools/list -> JSON-RPC error -> sleep 5s -> retry fails
        p_Opt-->>Host: timeout
      """)
  }

  @Test func repairsReservedSequenceParticipantsWithoutTouchingRealBlocksOrMessages() {
    let source = """
      sequenceDiagram
        participant Opt
        participant Loop as Event Loop
        participant End as Endpoint
        participant Alt
        participant Note as Notes Store
        opt Startup opt check
          Loop->>+Opt: check opt & end; connect
          alt Ready
            Opt-->>-End: forward -> ok; commit
          else Busy
            Note over Loop,End: opt end alt; retry
            Note left of Note: stored#59; kept
          end
        end
        activate Opt
        deactivate Opt
        destroy End
        Loop-xEnd: close
      """

    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains("participant p_Opt as Opt"))
    #expect(repaired.contains("participant p_Loop as Event Loop"))
    #expect(repaired.contains("participant p_End as Endpoint"))
    #expect(repaired.contains("participant p_Alt as Alt"))
    #expect(repaired.contains("participant p_Note as Notes Store"))
    #expect(repaired.contains("  opt Startup opt check\n"))
    #expect(repaired.contains("  p_Loop->>+p_Opt: check opt & end#59; connect"))
    #expect(repaired.contains("    alt Ready\n"))
    #expect(repaired.contains("      p_Opt-->>-p_End: forward -> ok#59; commit"))
    #expect(repaired.contains("    else Busy\n"))
    #expect(repaired.contains("      Note over p_Loop, p_End: opt end alt#59; retry"))
    #expect(repaired.contains("      Note left of p_Note: stored#59; kept"))
    #expect(repaired.contains("    end\n  end"))
    #expect(repaired.contains("  activate p_Opt"))
    #expect(repaired.contains("  deactivate p_Opt"))
    #expect(repaired.contains("  destroy p_End"))
    #expect(repaired.contains("  p_Loop-xp_End: close"))
  }

  @Test func repairsUndeclaredReservedSequenceEndpointsAndAvoidsAliasCollisions() {
    let undeclared = """
      sequenceDiagram
        Host->>Opt+: hello
        Opt-->>Host: world
      """
    let repairedUndeclared = MermaidRepair.repair(undeclared)
    #expect(repairedUndeclared == """
      sequenceDiagram
        Host->>+p_Opt: hello
        p_Opt-->>Host: world
        participant p_Opt as Opt
      """)

    let colliding = """
      sequenceDiagram
        participant p_Opt as Existing
        participant As as Alias Service
        participant Opt as Colliding Opt
        p_Opt<<->>Opt: sync
        Opt--)As: async
      """
    let repairedColliding = MermaidRepair.repair(colliding)
    #expect(repairedColliding.contains("participant p_Opt as Existing"))
    #expect(repairedColliding.contains("participant p_As as Alias Service"))
    #expect(repairedColliding.contains("participant p_2_Opt as Colliding Opt"))
    #expect(repairedColliding.contains("p_Opt<<->>p_2_Opt: sync"))
    #expect(repairedColliding.contains("p_2_Opt--)p_As: async"))
  }

  @Test func handlesArrowInParticipantAliasProseSemicolonsCreateDestroyConflictAndPostfixMinus() {
    let source = """
      sequenceDiagram
        participant Opt as Optional MCP (stdio -> JSON-RPC: 443)
        Actor ->> Worker+: boot; and warm cache
        Worker-->>Actor-: ready; break idle
        create participant Temp as Temp Job
        Actor->>Temp: run; else abort
        destroy Temp
        Actor->>Opt: done
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains("participant p_Opt as Optional MCP (stdio -> JSON-RPC: 443)"))
    #expect(repaired.contains("p_Actor ->> +Worker: boot#59; and warm cache"))
    #expect(repaired.contains("Worker-->>-p_Actor: ready#59; break idle"))
    #expect(repaired.contains("create participant Temp as Temp Job\n  p_Actor->>Temp: run#59; else abort\n  p_Actor->>p_Opt: done"))
    #expect(!repaired.contains("destroy Temp"))
  }

  @Test func preservesRealOptAndElseHeadersAndHandlesHyphenatedActorsAmpEntitiesAndDestroyLifecycle() {
    let source = """
      sequenceDiagram
        participant opt-service as Opt Worker
        create participant Ephemeral as Ignored Create
        alt status == 200; healthy
          Host->>opt-service: GET /api?a=1&amp;b=2
          opt-service()-->>Host: 200 OK
          destroy opt-service
        else -> fallback: retry
          Host->>Ephemeral: fallback
        end
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains("participant p_opt_service as Opt Worker"))
    #expect(repaired.contains("  participant Ephemeral as Ignored Create\n"))
    #expect(repaired.contains("alt status == 200#59; healthy"))
    #expect(repaired.contains("Host->>p_opt_service: GET /api?a=1&amp#59;b=2"))
    #expect(repaired.contains("destroy p_opt_service\n    p_opt_service()-->>Host: 200 OK"))
    #expect(repaired.contains("else -> fallback: retry"))
  }

  // MARK: - Flowcharts & Graphs

  @Test func repairsFlowchartLowercaseEndNodeWithoutTouchingSubgraphEnd() {
    let source = """
      flowchart TD
        subgraph backend
          A[Start] --> end
        end
        end --> B[After]
        style end fill:#f9f,stroke:#333
        class A,end highlighted
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired == """
      flowchart TD
        subgraph backend
          A[Start] --> n_end["end"]
        end
        n_end --> B[After]
        style n_end fill:#f9f,stroke:#333
        class A,n_end highlighted
      """)

    // When `end` has an explicit shape declaration elsewhere, bare references keep that shape & label.
    let shapedEnd = """
      flowchart LR
        A --> end
        end([Finished (ok)])
      """
    #expect(MermaidRepair.repair(shapedEnd) == """
      flowchart LR
        A --> n_end
        n_end(["Finished (ok)"])
      """)
  }

  @Test func quotesHostileFlowchartNodeEdgeAndSubgraphLabelsWhileKeepingShapes() {
    let source = """
      flowchart TD
        subgraph Auth (v2)
          A[foo (bar): baz] -->|check (x > 0) / fast| B(a/b: c)
          B -->|arr[0]| C{is (x > 0)?}
          C --> D([stadium (1)])
          D --> E[[subroutine [0]]]
          E --> F[(postgres (primary): 5432)]
          F --> G((circle (k)))
          G --> H{{hex (k: v)}}
          H --> I[/api/v2/session]
          I --> J[@scope/pkg]
          J --> K["already quoted (ok)"]
        end
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains(#"subgraph sub_1["Auth (v2)"]"#))
    #expect(repaired.contains(#"A["foo (bar): baz"] -->|"check (x > 0) / fast"| B("a/b: c")"#))
    #expect(repaired.contains(#"B -->|"arr[0]"| C{"is (x > 0)?"}"#))
    #expect(repaired.contains(#"C --> D(["stadium (1)"])"#))
    #expect(repaired.contains(#"D --> E[["subroutine [0]"]]"#))
    #expect(repaired.contains(#"E --> F[("postgres (primary): 5432")]"#))
    #expect(repaired.contains(#"F --> G(("circle (k)"))"#))
    #expect(repaired.contains(#"G --> H{{"hex (k: v)"}}"#))
    #expect(repaired.contains(#"H --> I["/api/v2/session"]"#))
    #expect(repaired.contains(#"I --> J["@scope/pkg"]"#))
    #expect(repaired.contains(#"J --> K["already quoted (ok)"]"#))
    #expect(repaired.hasSuffix("\n  end"))
  }

  @Test func preservesAlreadyValidQuotedArrowsAndPipesAlongsideRepairedNodes() {
    let source = """
      flowchart TD
        accDescr {
          Multi-line description
        }
        A["arr[0] --> arr[1]"] -->|"a | b"| click[Submit (now)]
        click <-- sync (v2) --> B
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains(#"A["arr[0] --> arr[1]"] -->|"a | b"| n_click["Submit (now)"]"#))
    #expect(repaired.contains(#"n_click <-- "sync (v2)" --> B"#))

    let nestedOps = """
      flowchart LR
        subgraph default pool = ~50ms
          X(f(x) --> g(x)) -- 5" bolt --> Y[arr[0] --> arr[1]]
        end
      """
    let repairedNested = MermaidRepair.repair(nestedOps)
    #expect(repairedNested.contains(#"subgraph sub_1["default pool = ~50ms"]"#))
    #expect(repairedNested.contains(#"X("f(x) --> g(x)") -- "5#quot; bolt" --> Y["arr[0] --> arr[1]"]"#))

    let invTrapAndQuotedCyl = """
      flowchart TD
        P[\\"arr[0] --> arr[1]"\\] --> Q[("1) First (2)")] --> R[foo (bar)]
      """
    let repairedTrap = MermaidRepair.repair(invTrapAndQuotedCyl)
    #expect(repairedTrap.contains(#"P[\"arr[0] --> arr[1]"\] --> Q[("1) First (2)")] --> R["foo (bar)"]"#))

    let frontmatterAndSemi = """
      ---
      title: Auth; Session
      ---
      sequenceDiagram
        participant Opt;
        Host->>Opt: check
      """
    let repairedFM = MermaidRepair.repair(frontmatterAndSemi)
    #expect(repairedFM.contains("title: Auth; Session"))
    #expect(repairedFM.contains("participant p_Opt as Opt\n  Host->>p_Opt: check"))

    let winPathAndAcc = """
      flowchart TD
        accDescr{ Overview (v2); start & end }
        W["C:\\Users\\"] --> X["Home"]; style end fill:#f9f
        X --> Y[12" pipe] --> Z[\u{201C}Quoted\u{201D}]
        Z --> end
      """
    let repairedWin = MermaidRepair.repair(winPathAndAcc)
    #expect(repairedWin.contains("accDescr{ Overview (v2); start & end }"))
    #expect(repairedWin.contains(#"W["C:\Users\"] --> X["Home"]; style n_end fill:#f9f"#))
    #expect(repairedWin.contains(#"X --> Y["12#quot; pipe"] --> Z["Quoted"]"#))
    #expect(repairedWin.contains(#"Z --> n_end["end"]"#))
  }

  @Test func handlesTrickyFlowchartBracketsOddQuotesReservedHyphensAndInlineEdges() {
    let source = """
      graph LR
        subgraph default
          start-node([1) Start job]) -. v1.2 .-> style-pass[12" pipe]
          style-pass -->|5" bolt| end-node[24" pipe]
        end
        subgraph Read, Write
          A [Step 1 (init)] -->|first (1)| B (1) Run "fast" job) -->|second (2)| C[Range [0, 1)]
          C --> D[(1) First (2)] --> E((a) + (b))
        end
      """
    let repaired = MermaidRepair.repair(source)
    #expect(repaired.contains(#"subgraph n_default["default"]"#))
    #expect(repaired.contains(#"start-node(["1) Start job"]) -. "v1.2" .-> n_style_pass["12#quot; pipe"]"#))
    #expect(repaired.contains(#"n_style_pass -->|"5#quot; bolt"| n_end_node["24#quot; pipe"]"#))
    #expect(repaired.contains(#"subgraph sub_1["Read, Write"]"#))
    #expect(repaired.contains(#"A["Step 1 (init)"] -->|"first (1)"| B("1) Run #quot;fast#quot; job") -->|"second (2)"| C["Range [0, 1)"]"#))
    #expect(repaired.contains(#"C --> D["(1) First (2)"] --> E("(a) + (b)")"#))
  }

  // MARK: - Envelope & Curly Quotes

  @Test func stripsNestedFencesZeroWidthSpacesAndCurlyQuotes() {
    let wrapped = "\u{FEFF}```mermaid\nflowchart TD\n  A[\u{201C}Kit\u{2019}s Service (v2)\u{201D}] --> B[\"Keep \u{201C}inner\u{201D}\"]\n```"
    #expect(MermaidSyntax.diagramType(wrapped) == "Flowchart")
    let repaired = MermaidRepair.repair(wrapped)
    #expect(repaired == "flowchart TD\n  A[\"Kit\u{2019}s Service (v2)\"] --> B[\"Keep \u{201C}inner\u{201D}\"]")
  }

  // MARK: - End-to-End Pele & WKWebView Rendering Proof

  @Test func validMermaidRunsPeleOnceWithoutFallbackAndGarbageStillFails() async {
    let valid = "flowchart TD\n  A\(UUID().uuidString.prefix(8))[\"Valid (ok)\"] --> B"
    let beforeRuns = MermaidLayout.runCount
    let validOutcome = await MermaidLayout.layout(valid)
    let afterRuns = MermaidLayout.runCount
    #expect((try? validOutcome.get()) != nil)
    #expect(afterRuns - beforeRuns == 1)

    for invalid in [
      "not a diagram \(UUID().uuidString.prefix(8))",
      "flowchart TD\n  A\(UUID().uuidString.prefix(8)) --> B -->",
      "sequenceDiagram\n  Host\(UUID().uuidString.prefix(8))->>",
    ] {
      #expect(await MermaidLayout.layout(invalid) == .failure(.invalidDiagram))
      #expect(await MermaidRenderer.shared.cachedFailure(source: invalid, theme: .dark))
    }
  }

  @Test(.timeLimit(.minutes(1)))
  @MainActor
  func rendersKitsSlackbotDiagramAndBrokenFlowchartEndToEndInWebView() async throws {
    defer { MermaidRenderer.shared.purge() }
    let tag = String(UUID().uuidString.prefix(8))

    let exactKitSlackbot = """
      sequenceDiagram
        participant Host as OpenCode Host
        participant Opt as Optional MCP (1 of 16)
        Host->>Opt: tools/list -> JSON-RPC error -> sleep 5s -> retry fails
        Opt-->>Host: timeout
      """
    let kitDiagram = try await MermaidRenderer.shared.diagram(source: exactKitSlackbot, theme: .dark)
    #expect(kitDiagram.size.width > 100 && kitDiagram.size.height > 80)
    #expect(pdfHasNonEmptyPage(kitDiagram.pdf))

    let slackbotSequence = """
      sequenceDiagram
        participant Host as OpenCode Host (\(tag))
        participant Opt as Optional MCP (1 of 16)
        Host->>+Opt: tools/list -> JSON-RPC error -> sleep 5s -> retry fails
        Opt-->>-Host: timeout; mark degraded
        create participant Loop as Retry Loop
        Host->>Loop: backoff; schedule retry
        Note over Host,Opt: fallback active; healthy
      """

    // Off-main Markdown parsing warms layout (including fallback repair) under the original source.
    let markdown = "Here is the trace:\n\n```mermaid\n\(slackbotSequence)\n```"
    let blocks = await Task.detached {
      OpenCodeMarkdownBlock.blocks(from: markdown, inlineCache: nil)
    }.value
    #expect(blocks.count == 2)
    if case let .mermaid(storedSource) = blocks.last?.kind {
      #expect(storedSource == slackbotSequence, "View Source keeps the unmodified original source")
    } else {
      Issue.record("Expected a .mermaid block")
    }

    let prewarmedSize = MermaidRenderer.shared.naturalSize(source: slackbotSequence, theme: .dark)
    #expect(prewarmedSize != nil)
    #expect(!MermaidRenderer.shared.cachedFailure(source: slackbotSequence, theme: .dark))

    let seqDiagram = try await MermaidRenderer.shared.diagram(source: slackbotSequence, theme: .dark)
    #expect(seqDiagram.size.width > 100 && seqDiagram.size.height > 80)
    #expect(MermaidRenderer.shared.cachedDiagram(source: slackbotSequence, theme: .dark)?.size == seqDiagram.size)
    #expect(pdfHasNonEmptyPage(seqDiagram.pdf))

    let display = MermaidDiagramCard.displaySize(seqDiagram.size, width: 360)
    let seqImage = try await MermaidRenderer.shared.image(source: slackbotSequence, theme: .dark, size: display, scale: 3)
    #expect(seqImage.size.width > 0 && seqImage.size.height > 0)
    let imageCacheKey = MermaidCacheKey(source: slackbotSequence, theme: .dark, width: display.width)
    #expect(MermaidRenderer.shared.cachedImage(imageCacheKey) != nil)

    // Also prove broken flowcharts render end-to-end into valid PDFs and images.
    let brokenFlowchart = """
      \u{FEFF}```mermaid
      flowchart TD
        subgraph Auth (v2 - \(tag))
          A[Check token (JWT): parse] -->|valid (200) / ok| end
        end
        end --> B{refresh (needed)?}
        B -->|no [skip]| C[/api/v2/session]
        style end fill:#2c2c2e,stroke:#0a84ff
      ```
      """
    let flowDiagram = try await MermaidRenderer.shared.diagram(source: brokenFlowchart, theme: .dark)
    #expect(flowDiagram.size.width > 80 && flowDiagram.size.height > 80)
    #expect(pdfHasNonEmptyPage(flowDiagram.pdf))
    let flowDisplay = MermaidDiagramCard.displaySize(flowDiagram.size, width: 360)
    let flowImage = try await MermaidRenderer.shared.image(source: brokenFlowchart, theme: .dark, size: flowDisplay, scale: 2)
    #expect(flowImage.size.width > 0 && flowImage.size.height > 0)
  }

  private nonisolated func pdfHasNonEmptyPage(_ data: Data) -> Bool {
    guard !data.isEmpty,
          let provider = CGDataProvider(data: data as CFData),
          let document = CGPDFDocument(provider),
          let page = document.page(at: 1)
    else { return false }
    let box = page.getBoxRect(.mediaBox)
    return box.width > 0 && box.height > 0
  }
}