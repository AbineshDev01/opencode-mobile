import CoreGraphics
import Foundation
import RuneMermaidKit
import Testing

struct RuneMermaidEngineTests {
  private static let slackbotSequence = """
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

  @Test func rendersSlackbotSequenceDiagramWithDarkOklabRectAndCleanLabels() {
    #expect(RuneMermaidEngine.isSupported(Self.slackbotSequence))

    let scene = RuneMermaidEngine.render(
      source: Self.slackbotSequence,
      dark: true,
      maxWidth: 390
    )
    #expect(scene != nil)
    guard let scene else { return }

    #expect(scene.diagramType == "Sequence diagram")
    #expect(scene.width > 100)
    #expect(scene.height > 100)
    #expect(scene.cardPad == 16)

    // Surface color is sRGB-encoded dark neutral (~0.073), not linear (~0.006).
    #expect(scene.surface.r > 0.05 && scene.surface.r < 0.15)
    #expect(scene.surface.a > 0.99)

    let allLabels = scene.pieces.flatMap(\.labels)
    #expect(allLabels.contains { $0.text.contains("Optional MCP (1 of 16)") })
    #expect(allLabels.contains { $0.text.contains("SLACKBOT") })

    // Labels have no opaque black backgrounds.
    for label in allLabels {
      #expect(label.background == nil)
      #expect(label.size.width > 0)
      #expect(label.size.height > 0)
    }

    // `rect rgb(220,245,220)` is OKLab-adapted into a dark low-luminance greenish band (alpha 0.55).
    let rectFill = scene.pieces
      .filter { $0.kind == .frame }
      .flatMap(\.ops)
      .compactMap { op -> RuneMermaidColor? in
        if case .fill(_, let color) = op, abs(color.a - 0.55) < 0.02 {
          return color
        }
        return nil
      }
      .first
    #expect(rectFill != nil)
    if let rectFill {
      #expect(rectFill.g > rectFill.r && rectFill.g > rectFill.b)
      #expect(rectFill.g < 0.35)
    }
  }

  @Test func rendersStreamingPrefixesSteadilyAndSettles() {
    let lines = [
      "flowchart TD",
      "  A[Start] --> B[Parse]",
      "  B --> C{Valid?}",
      "  C -->|Yes| D[Render]",
      "  C -->|No| E[Fallback]",
    ]
    let streamID: UInt64 = 42_001
    defer { RuneMermaidEngine.dropStream(streamID) }

    var buffer = lines[0]
    var previousFittedHeight: CGFloat = 0

    for line in lines.dropFirst() {
      buffer += "\n" + line
      let scene = RuneMermaidEngine.render(
        source: buffer,
        dark: true,
        maxWidth: 390,
        mode: .growing,
        streamID: streamID
      )
      #expect(scene != nil)
      guard let scene else { continue }
      #expect(scene.pieces.contains { $0.key == "n:A" && $0.kind == .node })
      #expect(scene.pieces.contains { $0.key == "e:A>B" && $0.kind == .edge })
      #expect(scene.fittedHeight >= previousFittedHeight - 0.5)
      previousFittedHeight = scene.fittedHeight
    }

    let settled = RuneMermaidEngine.render(
      source: buffer,
      dark: true,
      maxWidth: 390,
      mode: .settled,
      streamID: streamID
    )
    #expect(settled != nil)
    #expect(settled?.pieces.contains { $0.key == "n:D" } == true)
    #expect(settled?.pieces.contains { $0.key == "n:E" } == true)
  }

  @Test func rendersAllMajorDiagramTypes() {
    let cases: [(String, String)] = [
      ("flowchart TD\n  A[One] --> B[Two]", "Flowchart"),
      (Self.slackbotSequence, "Sequence diagram"),
      ("stateDiagram-v2\n  [*] --> Idle\n  Idle --> Busy : go", "State diagram"),
      ("classDiagram\n  class Engine {\n    +render()\n  }\n  Engine --> Scene", "Class diagram"),
      ("erDiagram\n  USER ||--o{ ORDER : places", "Entity relationship diagram"),
      ("gantt\n  title Build\n  section Core\n  Parse :a1, 2026-01-01, 3d", "Gantt chart"),
      ("pie\n  title Split\n  \"Rust\" : 80\n  \"Swift\" : 20", "Pie chart"),
      ("mindmap\n  root((Mermaid))\n    Parser\n    Layout", "Mind map"),
      ("gitGraph\n  commit id: \"init\"\n  branch feat\n  commit id: \"native\"", "Git graph"),
      ("timeline\n  title Releases\n  2026 : Native Engine", "Timeline"),
    ]

    for (source, expectedType) in cases {
      #expect(RuneMermaidEngine.isSupported(source))
      let scene = RuneMermaidEngine.render(source: source, dark: false, maxWidth: 390)
      #expect(scene != nil, "Expected \(expectedType) to render")
      #expect(scene?.diagramType == expectedType)
      #expect((scene?.pieces.isEmpty ?? true) == false)
    }
  }

  @Test func returnsNilForGarbageAndUnsupportedDiagrams() {
    for bad in ["", "   \n", "hello world", "kanban\n  todo", "{{{{"] {
      #expect(!RuneMermaidEngine.isSupported(bad))
      #expect(RuneMermaidEngine.render(source: bad, dark: true, maxWidth: 390) == nil)
    }
  }
}