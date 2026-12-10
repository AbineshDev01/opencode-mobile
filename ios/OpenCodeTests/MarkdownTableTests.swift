import Foundation
import Testing
@testable import OpenCode

struct MarkdownTableTests {
  @Test
  func pipeTableKeepsInlineCodePipesAndSurroundingBoldIntact() {
    let markdown = """
    | You said | Say this |
    |---|---|
    | "that quirk..." | **"The Johnson–Lindenstrauss lemma (a consequence of concentration of measure): in `d` dimensions, the number of unit vectors you can pack with `|dot(u, v)| ≤ ε` grows exponentially in `d`."** |
    """

    let blocks = OpenCodeMarkdownBlock.blocks(from: markdown, inlineCache: nil)
    #expect(blocks.count == 1)
    guard case let .table(header, rows) = blocks.first?.kind else {
      Issue.record("Expected a table block")
      return
    }
    #expect(header.map { String($0.characters) } == ["You said", "Say this"])
    #expect(rows.count == 1)
    #expect(rows[0].count == 2)
    #expect(String(rows[0][0].characters) == #""that quirk...""#)

    let second = rows[0][1]
    let expectedPlain = #""The Johnson–Lindenstrauss lemma (a consequence of concentration of measure): in d dimensions, the number of unit vectors you can pack with |dot(u, v)| ≤ ε grows exponentially in d.""#
    #expect(String(second.characters) == expectedPlain)
    #expect(!String(second.characters).contains("**"))
    #expect(!String(second.characters).contains("`"))

    let boldRuns = second.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
    #expect(!boldRuns.isEmpty)
    #expect(boldRuns.map { String(second[$0.range].characters) }.joined() == expectedPlain)

    let codeRuns = second.runs
      .filter { $0.inlinePresentationIntent?.contains(.code) == true }
      .map { String(second[$0.range].characters) }
    #expect(codeRuns == ["d", "|dot(u, v)| ≤ ε", "d"])

    // Streaming with InlineCache matches fresh parsing at every character boundary.
    let cache = OpenCodeMarkdownBlock.InlineCache()
    var previous: [OpenCodeMarkdownBlock] = []
    let characters = Array(markdown)
    for length in 0...characters.count {
      let prefix = String(characters.prefix(length))
      let fresh = OpenCodeMarkdownBlock.blocks(from: prefix, inlineCache: nil)
      previous = OpenCodeMarkdownBlock.blocks(from: prefix, inlineCache: cache, reusing: previous)
      #expect(previous == fresh)
    }

    // Live streaming via MarkdownStream (with MarkdownTailHeal) never leaks raw `**`
    // or splits into 3 columns while typing through `` `|dot(u, v)| ≤ ε` ``.
    var stream = MarkdownStream(inlineCache: nil)
    let secondCellStart = markdown.range(of: #"**"The"#)!.upperBound
    let startOffset = markdown.distance(from: markdown.startIndex, to: secondCellStart)
    for length in startOffset...characters.count {
      let prefix = String(characters.prefix(length))
      let liveBlocks = stream.update(prefix, streaming: length < characters.count)
      guard case let .table(_, liveRows)? = liveBlocks.first?.kind, let liveRow = liveRows.first else {
        Issue.record("Expected live table row at prefix length \(length)")
        return
      }
      #expect(liveRow.count == 2, "Unexpected column split at prefix length \(length): \(prefix)")
      let cellText = String(liveRow[1].characters)
      #expect(!cellText.contains("**"), "Raw ** leaked while streaming at length \(length): \(cellText)")
      #expect(!cellText.contains("`"), "Raw backtick leaked while streaming at length \(length): \(cellText)")
    }
  }

  @Test
  func splitTableCellsHandlesCodeSpansEscapesMathAndEmptyCells() {
    // Multi-backtick code spans, GFM §4.10 escaped `\|` inside code spans, and unclosed backticks.
    #expect(OpenCodeMarkdownBlock.splitTableCells("| ``a | b`` | c |") == ["``a | b``", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| ``a `|` b`` | c |") == ["``a `|` b``", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| `a \| b` | c |"#) == ["`a | b`", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| ``a \| b`` | c |"#) == ["``a | b``", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| `unclosed | b |") == ["`unclosed", "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| ``unclosed | b` | c |") == ["``unclosed", "b`", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| `unclosed | ``a | b`` | c |") == ["`unclosed", "``a | b``", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| \`a | b` |"#) == [#"\`a"#, "b`"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| \\`a | b` |"#) == [#"\\`a | b`"#])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| `\` | b |"#) == [#"`\`"#, "b"])

    // Escaped pipes and even/odd backslash runs outside code spans.
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| a \| b | c |"#) == ["a | b", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| a \\| b |"#) == [#"a \\"#, "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| a \\\| b | c |"#) == [#"a \\| b"#, "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| a \|"#) == ["a |"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| a \\|"#) == [#"a \\"#])

    // Inline math spans stay intact across all delimiters (including spaced `$$ … $$` and trailing text).
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| $|dot(u, v)| \le \varepsilon$ | ok |"#) == [#"$|dot(u, v)| \le \varepsilon$"#, "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| \(|x| + |y|\) | ok |"#) == [#"\(|x| + |y|\)"#, "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| $$|x| + |y|$$ | ok |"#) == ["$$|x| + |y|$$", "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| $$ |x| + |y| $$ | ok |"#) == ["$$ |x| + |y| $$", "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| $\|v\|_2 \le 1$ | norm |"#) == [#"$\|v\|_2 \le 1$"#, "norm"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $|x|$th | ok |") == ["$|x|$th", "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $|A|$B | ok |") == ["$|A|$B", "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$|x|$|$|y|$|") == ["$|x|$", "$|y|$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$P(A | B)$|$Q(C)$|") == ["$P(A | B)$", "$Q(C)$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$P(A | B)$|$HOME|") == ["$P(A | B)$", "$HOME"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $$ |x| + |y| $$ | $$ |") == ["$$ |x| + |y| $$", "$$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $$ P(A | B) $$ | $$ Q(C) $$ |") == ["$$ P(A | B) $$", "$$ Q(C) $$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| **$|x|$** | **$** |") == ["**$|x|$**", "**$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $P(A | B)$/$Q(C)$ | ok |") == ["$P(A | B)$/$Q(C)$", "ok"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $|$ | divides |") == ["$|$", "divides"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $||$ | parallel |") == ["$||$", "parallel"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| $|x|^*$ | dual |"#) == ["$|x|^*$", "dual"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| \(a \\) | b\) | ok |"#) == [#"\(a \\) | b\)"#, "ok"])

    // Currency, price tiers, formatted math in a later cell, and unclosed delimiters still split.
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | $10 |") == ["$5", "$10"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$5|$10|") == ["$5", "$10"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$5|$x$|") == ["$5", "$x$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$5|$(x)$|") == ["$5", "$(x)$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$5|$|x|$|") == ["$5", "$|x|$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$5|$-x$|") == ["$5", "$-x$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | $|x|$ |") == ["$5", "$|x|$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | **$x$** |") == ["$5", "**$x$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| Pro ($20) | Runs in **$O(n)$** |") == ["Pro ($20)", "Runs in **$O(n)$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | ($x$) |") == ["$5", "($x$)"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | See ($x$) |") == ["$5", "See ($x$)"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$|$|") == ["$", "$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|$$|$$|") == ["$$", "$$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| **$** | **$** |") == ["**$**", "**$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| **$$** | **$$** |") == ["**$$**", "**$$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| Mid | $$ | $$$ |") == ["Mid", "$$", "$$$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $$$ | Luxury | $$$ |") == ["$$$", "Luxury", "$$$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $$ | Notes | $$ |") == ["$$", "Notes", "$$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| Cost: $$ | Notes | Cost: $$ |") == ["Cost: $$", "Notes", "Cost: $$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | Notes | **$x$** | **$y$** |") == ["$5", "Notes", "**$x$**", "**$y$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $5 | Notes | word/$x$ | word/$y$ |") == ["$5", "Notes", "word/$x$", "word/$y$"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $unclosed | b |") == ["$unclosed", "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| $unclosed | **$x$** |") == ["$unclosed", "**$x$**"])
    #expect(OpenCodeMarkdownBlock.splitTableCells(#"| \(unclosed | b |"#) == [#"\(unclosed"#, "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| `echo $x` | `echo $y` |") == ["`echo $x`", "`echo $y`"])

    // Ordinary rows, streaming partial rows, and empty cells stay unchanged.
    #expect(OpenCodeMarkdownBlock.splitTableCells("| a | | c |") == ["a", "", "c"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| a | |") == ["a", ""])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| | |") == ["", ""])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| a | b") == ["a", "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("a | b") == ["a", "b"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("| a |") == ["a"])
    #expect(OpenCodeMarkdownBlock.splitTableCells("||") == [""])
    #expect(OpenCodeMarkdownBlock.splitTableCells("|") == [""])
    #expect(OpenCodeMarkdownBlock.splitTableCells("") == [""])
  }

  @Test
  func pipeTableRendersEscapedPipesCodeSpansAndInlineMath() {
    let markdown = #"""
    | Case | Value |
    |---|---|
    | code-escaped | `a \| b` |
    | double-backtick | ``a | b`` |
    | escaped-pipe | a \| b |
    | double-backslash | a \\| b |
    | trailing-escaped | a \|
    | dollar-math | $|dot(u, v)| \le \varepsilon$ |
    | paren-math | \(|x| + |y|\) |
    | currency | $5 | $10 |
    | empty | | c |
    """#

    let blocks = OpenCodeMarkdownBlock.blocks(from: markdown, inlineCache: nil)
    guard blocks.count == 1, case let .table(header, rows) = blocks[0].kind else {
      Issue.record("Expected a single table block")
      return
    }
    #expect(header.map { String($0.characters) } == ["Case", "Value"])
    #expect(rows.count == 9)

    // `a \| b` unescapes to inline code `a | b`
    #expect(rows[0].map { String($0.characters) } == ["code-escaped", "a | b"])
    #expect(rows[0][1].runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })

    // ``a | b`` stays inline code `a | b`
    #expect(rows[1].map { String($0.characters) } == ["double-backtick", "a | b"])
    #expect(rows[1][1].runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })

    // `a \| b` outside code spans renders literal `a | b` in one cell
    #expect(rows[2].map { String($0.characters) } == ["escaped-pipe", "a | b"])

    // `| double-backslash | a \\| b |` splits after `\\`, rendering `"a \"` and `"b"`
    #expect(rows[3].map { String($0.characters) } == ["double-backslash", #"a \"#, "b"])

    // Trailing `\|` is preserved as literal `|`
    #expect(rows[4].map { String($0.characters) } == ["trailing-escaped", "a |"])

    // Inline `$...$` and `\(...\)` math stay intact and keep their math attributes
    #expect(rows[5].count == 2)
    let dollarRun = rows[5][1].runs.first { MathSyntax.Delimiter(languageIdentifier: $0.languageIdentifier) == .dollar }
    #expect(dollarRun.map { String(rows[5][1][$0.range].characters) } == #"|dot(u, v)| \le \varepsilon"#)

    #expect(rows[6].count == 2)
    let parenRun = rows[6][1].runs.first { MathSyntax.Delimiter(languageIdentifier: $0.languageIdentifier) == .parenthesis }
    #expect(parenRun.map { String(rows[6][1][$0.range].characters) } == "|x| + |y|")

    // Currency `$5 | $10` splits into separate cells with no math runs
    #expect(rows[7].map { String($0.characters) } == ["currency", "$5", "$10"])
    #expect(rows[7][1].runs.allSatisfy { MathSyntax.Delimiter(languageIdentifier: $0.languageIdentifier) == nil })

    // Empty cell stays empty
    #expect(rows[8].map { String($0.characters) } == ["empty", "", "c"])
  }

  @Test
  func pipeTableMarkdownRoundTripsEscapedPipesCodeSpansAndMath() {
    let markdown = #"""
    | Kind | Sample |
    |---|---|
    | plain | a \| b |
    | slash | a \\\| b |
    | bold | **a \| b** |
    | code | `|dot(u, v)| ≤ ε` |
    | code-slash | `a \\| b` |
    | nested-code | ``a `|` b`` |
    | math | $|dot(u, v)| \le \varepsilon$ |
    """#

    let original = OpenCodeMarkdownBlock.blocks(from: markdown, inlineCache: nil)
    let serialized = OpenCodeMarkdownBlock.markdown(from: original)
    let reparsed = OpenCodeMarkdownBlock.blocks(from: serialized, inlineCache: nil)
    #expect(reparsed == original)
  }

  @Test
  func tailHealSkipsPipesInsideCodeMathAndEscapesInTableRows() {
    #expect(
      MarkdownTailHeal.healLastBlock("| a | b |\n|---|---|\n| x | **text `|dot(u, v)| ≤ ε` grows")
        == "| a | b |\n|---|---|\n| x | **text `|dot(u, v)| ≤ ε` grows**"
    )
    #expect(
      MarkdownTailHeal.healLastBlock("| a | b |\n|---|---|\n| x | **text `|dot")
        == "| a | b |\n|---|---|\n| x | **text `|dot`**"
    )
    #expect(
      MarkdownTailHeal.healLastBlock("| a | b |\n|---|---|\n| x | **a \\| b")
        == "| a | b |\n|---|---|\n| x | **a \\| b**"
    )
    #expect(
      MarkdownTailHeal.healLastBlock("| a | b |\n|---|---|\n| x | **$|x| + |y|$ grows")
        == "| a | b |\n|---|---|\n| x | **$|x| + |y|$ grows**"
    )
  }
}