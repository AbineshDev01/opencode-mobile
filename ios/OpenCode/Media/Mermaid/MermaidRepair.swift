import Foundation

/// Pure, deterministic syntax-repair pass for common LLM Mermaid mistakes,
/// run only after Pele rejects the unmodified diagram source.
nonisolated enum MermaidRepair {
  static func repair(_ source: String) -> String {
    let unwrapped = unwrapEnvelope(source)
    let normalized = normalizeCurlyQuotes(unwrapped)
    let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard let (keyword, headerIndex) = firstDiagramKeyword(in: lines) else {
      return normalized
    }
    switch keyword {
    case "sequencediagram":
      return repairSequenceDiagram(lines, headerIndex: headerIndex)
    case "flowchart", "flowchart-elk", "graph":
      return repairFlowchart(lines, headerIndex: headerIndex)
    default:
      return normalized
    }
  }

  // MARK: Envelope & Delimiters

  /// Strips BOM/zero-width characters and unwraps accidental outer Markdown
  /// code fences (` ```mermaid ... ``` ` or ` ~~~mermaid ... ~~~ `).
  static func unwrapEnvelope(_ source: String) -> String {
    var cleaned = source
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    cleaned.removeAll { ch in
      ch == "\u{FEFF}" || ch == "\u{200B}" || ch == "\u{200C}" || ch == "\u{200D}" || ch == "\u{2060}"
    }
    var lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var changedFence = false
    while let firstNonBlank = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
      let opener = lines[firstNonBlank].trimmingCharacters(in: .whitespaces)
      guard isOpeningFence(opener) else { break }
      changedFence = true
      lines.removeSubrange(0...firstNonBlank)
      if let lastNonBlank = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
         isClosingFence(lines[lastNonBlank].trimmingCharacters(in: .whitespaces)) {
        lines.removeSubrange(lastNonBlank..<lines.count)
      }
    }
    if let lastNonBlank = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
       isClosingFence(lines[lastNonBlank].trimmingCharacters(in: .whitespaces)) {
      changedFence = true
      lines.removeSubrange(lastNonBlank..<lines.count)
    }
    return changedFence ? lines.joined(separator: "\n") : cleaned
  }

  private static func isOpeningFence(_ trimmed: String) -> Bool {
    for marker: Character in ["`", "~"] {
      let ticks = trimmed.prefix { $0 == marker }
      guard ticks.count >= 3 else { continue }
      let info = trimmed.dropFirst(ticks.count).trimmingCharacters(in: .whitespaces).lowercased()
      if info.isEmpty || info == "mermaid" { return true }
    }
    return false
  }

  private static func isClosingFence(_ trimmed: String) -> Bool {
    for marker: Character in ["`", "~"] {
      if trimmed.count >= 3 && trimmed.allSatisfy({ $0 == marker }) { return true }
    }
    return false
  }

  /// Replaces smart/curly quotes used as Mermaid string delimiters while
  /// preserving curly quotes inside already straight-quoted strings and
  /// apostrophes inside contractions/possessives (`Kit’s`).
  private static func normalizeCurlyQuotes(_ text: String) -> String {
    guard text.contains(where: { $0 == "\u{201C}" || $0 == "\u{201D}" || $0 == "\u{2018}" || $0 == "\u{2019}" }) else {
      return text
    }
    let chars = Array(text)
    var out: [Character] = []
    out.reserveCapacity(chars.count)
    var inStraightDoubleQuote = false
    for i in chars.indices {
      let ch = chars[i]
      if ch == "\n" {
        inStraightDoubleQuote = false
        out.append(ch)
      } else if ch == "\"" {
        if inStraightDoubleQuote {
          inStraightDoubleQuote = false
        } else if hasClosingQuoteOnLine(chars, after: i) {
          inStraightDoubleQuote = true
        }
        out.append(ch)
      } else if ch == "\u{201C}" || ch == "\u{201D}" {
        out.append(inStraightDoubleQuote ? ch : "\"")
      } else if ch == "\u{2018}" {
        out.append(inStraightDoubleQuote ? ch : "'")
      } else if ch == "\u{2019}" {
        if inStraightDoubleQuote {
          out.append(ch)
        } else {
          let prevWord = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
          let nextWord = i + 1 < chars.count && (chars[i + 1].isLetter || chars[i + 1].isNumber)
          out.append(prevWord && nextWord ? ch : "'")
        }
      } else {
        out.append(ch)
      }
    }
    return String(out)
  }

  private static func hasClosingQuoteOnLine(_ chars: [Character], after index: Int) -> Bool {
    var j = index + 1
    while j < chars.count && chars[j] != "\n" {
      if chars[j] == "\"" { return true }
      j += 1
    }
    return false
  }

  // MARK: Shared Header & Directive Scanning

  struct PassthroughBlockState {
    var inDirective = false
    var inAccDescrBlock = false

    mutating func skipCommentOrDirective(_ trimmed: String, allowHashComment: Bool = false) -> Bool {
      if inDirective {
        if trimmed.contains("}%%") { inDirective = false }
        return true
      }
      if trimmed.isEmpty || trimmed.hasPrefix("%%") || (allowHashComment && trimmed.hasPrefix("#")) {
        if trimmed.hasPrefix("%%{") && !trimmed.contains("}%%") { inDirective = true }
        return true
      }
      return false
    }

    mutating func shouldSkip(_ trimmed: String, allowHashComment: Bool = false) -> Bool {
      if inAccDescrBlock {
        if trimmed.contains("}") { inAccDescrBlock = false }
        return true
      }
      if skipCommentOrDirective(trimmed, allowHashComment: allowHashComment) { return true }
      let lower = trimmed.lowercased()
      if lower.hasPrefix("accdescr") || lower.hasPrefix("acctitle") {
        let rest = trimmed.dropFirst(8).drop { $0 == " " || $0 == "\t" }
        if rest.first == ":" { return true }
        if lower.hasPrefix("accdescr"), rest.first == "{" {
          if !rest.contains("}") { inAccDescrBlock = true }
          return true
        }
      }
      return false
    }
  }

  static func trailingHorizontalWS<S: StringProtocol>(_ text: S) -> String {
    String(text.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
  }

  static func firstDiagramKeyword<S: Sequence>(in lines: S) -> (keyword: String, index: Int)? where S.Element: StringProtocol {
    var inFrontMatter = false
    var passthrough = PassthroughBlockState()
    for (index, line) in lines.enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed == "---" && (index == 0 || inFrontMatter) {
        inFrontMatter.toggle()
        continue
      }
      if inFrontMatter {
        if trimmed == "..." { inFrontMatter = false }
        continue
      }
      if passthrough.skipCommentOrDirective(trimmed) { continue }
      let keyword = trimmed.prefix { !$0.isWhitespace && $0 != ";" && $0 != ":" && $0 != "{" }.lowercased()
      return keyword.isEmpty ? nil : (keyword, index)
    }
    return nil
  }

  // MARK: - Sequence Diagram Repair

  /// Case-insensitive tokens lexed before `ACTOR` by Pele/Mermaid's sequence lexer.
  private static let sequenceReservedKeywords: Set<String> = [
    "opt", "alt", "else", "end", "loop", "par", "par_over", "and", "rect",
    "note", "box", "critical", "option", "break", "activate", "deactivate",
    "create", "destroy", "autonumber", "link", "links", "properties", "details",
    "title", "acctitle", "accdescr", "participant", "actor", "as", "over", "off",
    "sequencediagram",
  ]

  private static let sequenceBlockOpeners: Set<String> = [
    "loop", "rect", "opt", "alt", "par", "par_over", "critical", "break", "box",
  ]

  private static let sequenceRestOfLineKeywords: Set<String> = [
    "loop", "rect", "opt", "alt", "else", "par", "par_over", "and",
    "critical", "option", "break", "box", "title", "acctitle", "accdescr", "note",
  ]

  /// Sequence message arrows ordered longest-first so `-->>` wins over `-->` and `->`.
  private static let sequenceArrows: [String] = [
    "<<-->>", "<<->>",
    "--|\\", "--|/", "--\\\\", "--//", "/|--", "\\|--", "//--", "\\\\--",
    "-->>", "-->", "--x", "--X", "--)",
    "-|\\", "-|/", "-\\\\", "-//", "/|-", "\\|-", "//-", "\\\\-",
    "->>", "->", "-x", "-X", "-)",
  ]

  private enum AmbiguousArrowKind {
    case none
    case blockOpener
    case divider(parentBlocks: Set<String>)
  }

  private struct SequenceArrow {
    let indent: String
    let fromPrefixMod: String
    let from: String
    let fromSuffixMod: String
    let wsBeforeArrow: String
    let arrow: String
    let wsAfterArrow: String
    let toPrefixMod: String
    let to: String
    let toSuffixMod: String
    let wsBeforeColon: String
    let message: String
    let relocatedMod: Bool
    let ambiguous: AmbiguousArrowKind
  }

  private enum SequenceLine {
    case passthrough(String)
    case raw(String)
    case participant(indent: String, createPrefix: String, kind: String, rawID: String, config: String, label: String?)
    case arrow(SequenceArrow)
    case note(indent: String, placement: String, actors: [String], wsBeforeColon: String, message: String)
    case actorCommand(indent: String, command: String, actor: String)
    case actorMetadata(indent: String, keyword: String, actor: String, wsBeforeColon: String, rest: String)
  }

  private enum SequenceBlockToken {
    case opener(String)
    case divider(parentBlocks: Set<String>)
    case end

    static let dividerParents: [String: Set<String>] = [
      "else": ["alt"],
      "and": ["par", "par_over"],
      "option": ["critical"],
    ]

    static func parse(_ statement: String, checkArrow: Bool = false) -> Self? {
      let trimmed = statement.trimmingCharacters(in: .whitespaces)
      let lower = trimmed.lowercased()
      if lower == "end" { return .end }
      let first = String(lower.prefix { $0.isLetter || $0 == "_" })
      let rest = lower.dropFirst(first.count)
      guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
      if checkArrow, findSequenceArrow(in: trimmed) != nil { return nil }
      if sequenceBlockOpeners.contains(first) { return .opener(first) }
      if let parents = dividerParents[first] { return .divider(parentBlocks: parents) }
      return nil
    }

    @discardableResult
    func apply(to stack: inout [String]) -> Bool {
      switch self {
      case let .opener(name):
        stack.append(name)
        return true
      case .end:
        _ = stack.popLast()
        return false
      case .divider:
        return false
      }
    }
  }

  private static func repairSequenceDiagram(_ rawLines: [String], headerIndex: Int) -> String {
    let lines = expandSequenceLines(rawLines, headerIndex: headerIndex)
    var parsed: [SequenceLine] = []
    parsed.reserveCapacity(lines.count)

    var declaredActors = Set<String>()
    var knownActors = Set<String>()
    var explicitOpenBlocks = 0
    var endCount = 0
    var passthrough = PassthroughBlockState()

    for (index, line) in lines.enumerated() {
      if index <= headerIndex {
        parsed.append(.passthrough(line))
        continue
      }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if passthrough.shouldSkip(trimmed, allowHashComment: true) {
        parsed.append(.passthrough(line))
        continue
      }

      let stmt = parseSequenceLine(line)
      switch stmt {
      case let .participant(_, _, _, rawID, _, _):
        declaredActors.insert(rawID)
        knownActors.insert(rawID)
      case let .note(_, _, actors, _, _):
        for actor in actors { knownActors.insert(actor) }
      case let .actorCommand(_, _, actor):
        knownActors.insert(actor)
      case let .actorMetadata(_, _, actor, _, _):
        knownActors.insert(actor)
      case let .arrow(msg):
        if case .none = msg.ambiguous {
          knownActors.insert(msg.from)
          knownActors.insert(msg.to)
        }
      case .raw:
        switch SequenceBlockToken.parse(trimmed) {
        case .end: endCount += 1
        case .opener: explicitOpenBlocks += 1
        default: break
        }
      case .passthrough:
        break
      }
      parsed.append(stmt)
    }

    // Resolve lines like `Opt ->> Host: msg` or `Option -->> Host: ok` with block-stack awareness.
    var activeBlockStack: [String] = []
    for i in parsed.indices {
      switch parsed[i] {
      case let .raw(raw):
        SequenceBlockToken.parse(raw)?.apply(to: &activeBlockStack)
      case let .arrow(msg):
        switch msg.ambiguous {
        case .none:
          break
        case .blockOpener where explicitOpenBlocks < endCount && !declaredActors.contains(msg.from):
          explicitOpenBlocks += 1
          activeBlockStack.append(msg.from.lowercased())
          parsed[i] = .raw(lines[i])
        case let .divider(parents) where activeBlockStack.last.map(parents.contains) == true && !declaredActors.contains(msg.from):
          parsed[i] = .raw(lines[i])
        case .blockOpener, .divider:
          knownActors.insert(msg.from)
          knownActors.insert(msg.to)
        }
      default:
        break
      }
    }

    var usedLower = Set(knownActors.map { $0.lowercased() })
    var aliases: [String: String] = [:]
    var referencedReservedOrder: [String] = []

    func resolveActor(_ rawID: String) -> String {
      let trimmed = rawID.trimmingCharacters(in: .whitespaces)
      guard isSequenceReservedActor(trimmed) else { return trimmed }
      if let existing = aliases[trimmed] { return existing }
      let stem = String(trimmed.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
      var candidate = "p_\(stem)"
      var counter = 2
      while usedLower.contains(candidate.lowercased()) || sequenceReservedKeywords.contains(candidate.lowercased()) {
        candidate = "p_\(counter)_\(stem)"
        counter += 1
      }
      usedLower.insert(candidate.lowercased())
      aliases[trimmed] = candidate
      referencedReservedOrder.append(trimmed)
      return candidate
    }

    // Determine which `create participant` lines stay `create`: actor not yet seen,
    // no intervening `create`, and next message has `to == rawID`.
    var validCreateIndices = Set<Int>()
    var seenForCreate = Set<String>()
    for (index, stmt) in parsed.enumerated() {
      switch stmt {
      case let .participant(_, createPrefix, _, rawID, _, _):
        if !createPrefix.isEmpty,
           !seenForCreate.contains(rawID),
           nextMessageBeforeCreate(in: parsed, after: index)?.to == rawID {
          validCreateIndices.insert(index)
        }
        seenForCreate.insert(rawID)
      case let .arrow(msg):
        seenForCreate.insert(msg.from)
        seenForCreate.insert(msg.to)
      case let .note(_, _, actors, _, _):
        for a in actors { seenForCreate.insert(a) }
      case let .actorCommand(_, command, actor) where command.lowercased() != "destroy":
        seenForCreate.insert(actor)
      case let .actorMetadata(_, _, actor, _, _):
        seenForCreate.insert(actor)
      default:
        break
      }
    }

    var output: [String] = []
    output.reserveCapacity(parsed.count + 4)
    var pendingCreate = false
    var lastDestroyableArrow: (outputIndex: Int, from: String, to: String)?

    for (index, stmt) in parsed.enumerated() {
      switch stmt {
      case let .passthrough(raw):
        output.append(raw)
      case let .raw(raw):
        if SequenceBlockToken.parse(raw) != nil {
          lastDestroyableArrow = nil
        }
        output.append(escapeSequenceHeaderSemicolonsIfNeeded(raw))
      case let .participant(indent, createPrefix, kind, rawID, config, label):
        let keepCreate = !createPrefix.isEmpty && validCreateIndices.contains(index)
        let effectiveCreate = keepCreate ? createPrefix : ""
        if keepCreate { pendingCreate = true }
        let resolved = resolveActor(rawID)
        let effectiveLabel = (label ?? (resolved != rawID ? rawID : nil)).map(escapeSequenceSemicolons)
        if resolved != rawID || effectiveCreate != createPrefix || effectiveLabel != label {
          let asClause = effectiveLabel.map { " as \($0)" } ?? ""
          output.append("\(indent)\(effectiveCreate)\(kind) \(resolved)\(config)\(asClause)")
        } else {
          output.append(lines[index])
        }
      case let .arrow(a):
        let rFrom = resolveActor(a.from)
        let rTo = resolveActor(a.to)
        let rMsg = escapeSequenceSemicolons(a.message)
        let arrowOutIdx = output.count
        if rFrom != a.from || rTo != a.to || rMsg != a.message || a.relocatedMod {
          output.append("\(a.indent)\(a.fromPrefixMod)\(rFrom)\(a.fromSuffixMod)\(a.wsBeforeArrow)\(a.arrow)\(a.wsAfterArrow)\(a.toPrefixMod)\(rTo)\(a.toSuffixMod)\(a.wsBeforeColon):\(rMsg)")
        } else {
          output.append(lines[index])
        }
        // Pele's `addMessage` handles `lastCreated` and `lastDestroyed` mutually exclusively:
        // a creating arrow cannot also be used to absorb a relocated `destroy`.
        if pendingCreate {
          pendingCreate = false
          lastDestroyableArrow = nil
        } else {
          lastDestroyableArrow = (arrowOutIdx, a.from, a.to)
        }
      case let .note(indent, placement, actors, wsBeforeColon, msg):
        let rActors = actors.map(resolveActor)
        let rMsg = escapeSequenceSemicolons(msg)
        if rActors != actors || rMsg != msg {
          output.append("\(indent)\(placement) \(rActors.joined(separator: ", "))\(wsBeforeColon):\(rMsg)")
        } else {
          output.append(lines[index])
        }
      case let .actorCommand(indent, command, actor):
        let rActor = resolveActor(actor)
        let rendered = rActor != actor ? "\(indent)\(command) \(rActor)" : lines[index]
        if command.lowercased() == "destroy" {
          let nextValid = !pendingCreate && nextMessageBeforeCreate(in: parsed, after: index, validCreates: validCreateIndices)
            .map { $0.from == actor || $0.to == actor } == true
          if nextValid {
            output.append(rendered)
            lastDestroyableArrow = nil
          } else if let prev = lastDestroyableArrow, prev.from == actor || prev.to == actor {
            output.insert(rendered, at: prev.outputIndex)
            lastDestroyableArrow = nil
          }
        } else {
          output.append(rendered)
        }
      case let .actorMetadata(indent, keyword, actor, wsBeforeColon, rest):
        let rActor = resolveActor(actor)
        let rRest = escapeSequenceSemicolons(rest)
        if rActor != actor || rRest != rest {
          output.append("\(indent)\(keyword) \(rActor)\(wsBeforeColon):\(rRest)")
        } else {
          output.append(lines[index])
        }
      }
    }

    for rawID in referencedReservedOrder where !declaredActors.contains(rawID) {
      if let alias = aliases[rawID] {
        output.append("  participant \(alias) as \(escapeSequenceSemicolons(rawID))")
      }
    }

    return output.joined(separator: "\n")
  }

  private static func nextMessageBeforeCreate(
    in parsed: [SequenceLine],
    after index: Int,
    validCreates: Set<Int>? = nil
  ) -> (from: String, to: String)? {
    for j in (index + 1)..<parsed.count {
      switch parsed[j] {
      case let .participant(_, createPrefix, _, _, _, _) where !createPrefix.isEmpty:
        if validCreates == nil || validCreates?.contains(j) == true {
          return nil
        }
      case let .arrow(a):
        return (a.from, a.to)
      default:
        break
      }
    }
    return nil
  }

  private static func restOfLineHeaderPrefixLength<S: StringProtocol>(_ statement: S) -> Int? {
    let lower = statement.lowercased()
    let first = String(lower.prefix { $0.isLetter || $0 == "_" })
    guard sequenceRestOfLineKeywords.contains(first), first != "note" else { return nil }
    let rest = lower.dropFirst(first.count)
    return (rest.first?.isWhitespace == true || rest.first == ":") ? first.count : nil
  }

  private static func escapeSequenceHeaderSemicolonsIfNeeded(_ line: String) -> String {
    guard line.contains(";") else { return line }
    let indent = String(line.prefix { $0 == " " || $0 == "\t" })
    let body = line.dropFirst(indent.count)
    guard let kwLen = restOfLineHeaderPrefixLength(body) else { return line }
    return indent + String(body.prefix(kwLen)) + escapeSequenceSemicolons(String(body.dropFirst(kwLen)))
  }

  private static func isSequenceReservedActor(_ id: String) -> Bool {
    guard !id.isEmpty else { return false }
    let lower = id.lowercased()
    if sequenceReservedKeywords.contains(lower) { return true }
    if lower.hasPrefix("left of") || lower.hasPrefix("right of") { return true }
    let firstWord = String(lower.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
    return sequenceReservedKeywords.contains(firstWord)
  }

  /// Splits statement-separating semicolons onto their own lines while leaving
  /// prose semicolons inside messages, notes, headers, and `as` labels intact for `#59;` escaping.
  private static func expandSequenceLines(_ lines: [String], headerIndex: Int) -> [String] {
    var spareEnds = countUnmatchedStandaloneEnds(lines, from: headerIndex + 1)
    var result: [String] = []
    result.reserveCapacity(lines.count)
    var blockStack: [String] = []
    var passthrough = PassthroughBlockState()

    for (index, line) in lines.enumerated() {
      if index < headerIndex {
        result.append(line)
        continue
      }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if index > headerIndex && passthrough.shouldSkip(trimmed, allowHashComment: true) {
        result.append(line)
        continue
      }
      let indent = String(line.prefix { $0 == " " || $0 == "\t" })
      let segments = splitSequenceSemicolons(trimmed, isHeader: index == headerIndex, blockStack: &blockStack, spareEnds: &spareEnds)
      if segments.count == 1 && segments[0] == trimmed {
        result.append(line)
      } else {
        for (segIdx, seg) in segments.enumerated() {
          let pad = index == headerIndex && segIdx > 0 ? "  " : indent
          result.append(pad + seg)
        }
      }
    }
    return result
  }

  private static func countUnmatchedStandaloneEnds(_ lines: [String], from startIndex: Int) -> Int {
    guard startIndex < lines.count else { return 0 }
    var openers = 0
    var ends = 0
    var passthrough = PassthroughBlockState()
    for i in startIndex..<lines.count {
      let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
      if passthrough.shouldSkip(trimmed, allowHashComment: true) { continue }
      let firstSegment = String(trimmed.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
      let uncommented = stripTrailingSequenceComment(firstSegment)
      switch SequenceBlockToken.parse(uncommented.lowercased() == "end" ? uncommented : firstSegment, checkArrow: true) {
      case .end: ends += 1
      case .opener: openers += 1
      default: break
      }
    }
    return max(0, ends - openers)
  }

  private static func stripTrailingSequenceComment(_ text: String) -> String {
    guard let range = text.range(of: "%%") else { return text.trimmingCharacters(in: .whitespaces) }
    return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
  }

  private static func splitSequenceSemicolons(
    _ trimmed: String,
    isHeader: Bool,
    blockStack: inout [String],
    spareEnds: inout Int
  ) -> [String] {
    guard trimmed.contains(";") else {
      updateSequenceBlockStack(for: stripTrailingSequenceComment(trimmed), blockStack: &blockStack)
      return [trimmed]
    }
    let chars = Array(trimmed)
    var segments: [String] = []
    var start = 0
    var inQuotes = false
    var braceDepth = 0
    var seenColon = false
    var seenAs = false

    var i = 0
    while i < chars.count {
      let ch = chars[i]
      if ch == "\"" {
        inQuotes.toggle()
      } else if !inQuotes {
        if ch == "{" && i > 0 && chars[i - 1] == "@" {
          braceDepth += 1
        } else if ch == "}" && braceDepth > 0 {
          braceDepth -= 1
        } else if braceDepth == 0 {
          let currentSoFar = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
          if !seenColon && !seenAs && restOfLineHeaderPrefixLength(currentSoFar) == nil,
             i + 1 < chars.count && ch == "%" && chars[i + 1] == "%" {
            break
          }
          if ch == ":" {
            seenColon = true
          } else if !seenColon && matchesWordAs(chars, at: i) {
            seenAs = true
          } else if ch == ";" && !isEntitySemicolon(chars, at: i) {
            let current = currentSoFar
            let remainder = String(chars[(i + 1)...]).trimmingCharacters(in: .whitespaces)
            let shouldSplit: Bool
            if isHeader && segments.isEmpty {
              shouldSplit = true
            } else if !seenColon && !seenAs && restOfLineHeaderPrefixLength(current) == nil {
              shouldSplit = true
            } else {
              var probeStack = blockStack
              updateSequenceBlockStack(for: current, blockStack: &probeStack)
              shouldSplit = startsWithSequenceStatement(remainder, blockStack: probeStack, spareEnds: spareEnds)
            }
            if shouldSplit {
              appendSplitSegment(current, stackInput: current, to: &segments, blockStack: &blockStack, spareEnds: &spareEnds)
              start = i + 1
              seenColon = false
              seenAs = false
            }
          }
        }
      }
      i += 1
    }
    let tail = String(chars[start...]).trimmingCharacters(in: .whitespaces)
    appendSplitSegment(tail, stackInput: stripTrailingSequenceComment(tail), to: &segments, blockStack: &blockStack, spareEnds: &spareEnds)
    return segments.isEmpty ? [trimmed] : segments
  }

  private static func appendSplitSegment(
    _ segment: String,
    stackInput: String,
    to segments: inout [String],
    blockStack: inout [String],
    spareEnds: inout Int
  ) {
    guard !segment.isEmpty else { return }
    let isContinuation = !segments.isEmpty
    let grew = updateSequenceBlockStack(for: stackInput, blockStack: &blockStack)
    if isContinuation && grew && spareEnds > 0 {
      spareEnds -= 1
    }
    segments.append(segment)
  }

  @discardableResult
  private static func updateSequenceBlockStack(for statement: String, blockStack: inout [String]) -> Bool {
    SequenceBlockToken.parse(statement, checkArrow: true)?.apply(to: &blockStack) ?? false
  }

  private static func startsWithSequenceStatement(_ text: String, blockStack: [String], spareEnds: Int) -> Bool {
    guard !text.isEmpty else { return false }
    let firstSegment = String(text.prefix { $0 != ";" }).trimmingCharacters(in: .whitespaces)
    let lower = firstSegment.lowercased()
    if lower == "autonumber" || lower.hasPrefix("autonumber ") { return true }
    for prefix in ["participant ", "actor ", "create participant ", "create actor ", "activate ", "deactivate ", "destroy "] {
      if lower.hasPrefix(prefix) { return true }
    }
    if lower.hasPrefix("note ") && firstSegment.contains(":") {
      let afterNote = lower.dropFirst(5).trimmingCharacters(in: .whitespaces)
      if afterNote.hasPrefix("over ") || afterNote.hasPrefix("left of ") || afterNote.hasPrefix("right of ") {
        return true
      }
    }
    if let token = SequenceBlockToken.parse(firstSegment) {
      return switch token {
      case .end:
        !blockStack.isEmpty
      case let .divider(parents):
        blockStack.last.map(parents.contains) == true
      case .opener:
        text.split(separator: ";").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "end" } || spareEnds > 0
      }
    }
    if let colon = firstSegment.firstIndex(of: ":") {
      let beforeColon = String(firstSegment[..<colon])
      if findSequenceArrow(in: beforeColon) != nil { return true }
    }
    return false
  }

  private static func matchesWordAs(_ chars: [Character], at index: Int) -> Bool {
    guard index > 0, index + 2 < chars.count, chars[index - 1].isWhitespace else { return false }
    let c0 = chars[index].lowercased()
    let c1 = chars[index + 1].lowercased()
    return c0 == "a" && c1 == "s" && chars[index + 2].isWhitespace
  }

  private static func parseSequenceLine(_ line: String) -> SequenceLine {
    let indent = String(line.prefix { $0 == " " || $0 == "\t" })
    let body = String(line.dropFirst(indent.count)).trimmingCharacters(in: .whitespaces)
    let lower = body.lowercased()

    if let participant = parseSequenceParticipant(indent: indent, body: body, lower: lower) {
      return participant
    }
    if let note = parseSequenceNote(indent: indent, body: body, lower: lower) {
      return note
    }
    if let metadata = parseSequenceMetadata(indent: indent, body: body, lower: lower) {
      return metadata
    }
    if let arrow = parseSequenceArrowLine(indent: indent, body: body) {
      return arrow
    }
    if let command = parseSequenceCommand(indent: indent, body: body, lower: lower) {
      return command
    }
    return .raw(line)
  }

  private static func parseSequenceParticipant(indent: String, body: String, lower: String) -> SequenceLine? {
    var rest = body[...]
    var lowerRest = lower[...]
    var createPrefix = ""
    if lowerRest.hasPrefix("create"),
       lowerRest.dropFirst(6).first?.isWhitespace == true {
      let afterCreate = rest.dropFirst(6)
      let wsCount = afterCreate.prefix { $0.isWhitespace }.count
      createPrefix = String(rest.prefix(6 + wsCount))
      rest = rest.dropFirst(6 + wsCount)
      lowerRest = lowerRest.dropFirst(6 + wsCount)
    }
    let kindLength: Int
    if lowerRest.hasPrefix("participant"), lowerRest.dropFirst(11).first?.isWhitespace == true {
      kindLength = 11
    } else if lowerRest.hasPrefix("actor"), lowerRest.dropFirst(5).first?.isWhitespace == true {
      kindLength = 5
    } else {
      return nil
    }
    let kind = String(rest.prefix(kindLength))
    let tail = String(rest.dropFirst(kindLength)).trimmingCharacters(in: .whitespaces)
    guard !tail.isEmpty else { return nil }

    // Reject `Actor ->> Host: msg` or `Participant() ->> Host: msg` so it falls through to `.arrow`.
    if createPrefix.isEmpty {
      var probe = tail[...]
      if probe.hasPrefix("()") {
        probe = probe.dropFirst(2).drop { $0.isWhitespace }
      }
      if sequenceArrows.contains(where: { probe.hasPrefix($0) }) {
        return nil
      }
    }

    let chars = Array(tail)
    if let atIdx = findConfigStart(in: chars),
       let closeBrace = chars[atIdx...].firstIndex(of: "}") {
      let rawID = String(chars[0..<atIdx]).trimmingCharacters(in: .whitespaces)
      guard !rawID.isEmpty, findSequenceArrow(in: rawID) == nil, !rawID.contains(":") else { return nil }
      let config = String(chars[atIdx...closeBrace])
      let afterConfig = String(chars[(closeBrace + 1)...]).trimmingCharacters(in: .whitespaces)
      if afterConfig.lowercased().hasPrefix("as"),
         afterConfig.dropFirst(2).first?.isWhitespace == true {
        let label = String(afterConfig.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return .participant(indent: indent, createPrefix: createPrefix, kind: kind, rawID: rawID, config: config, label: label)
      }
      return afterConfig.isEmpty
        ? .participant(indent: indent, createPrefix: createPrefix, kind: kind, rawID: rawID, config: config, label: nil)
        : nil
    }

    var i = 1
    while i + 2 < chars.count {
      if matchesWordAs(chars, at: i) {
        let id = String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
        let label = String(chars[(i + 3)...]).trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty, findSequenceArrow(in: id) == nil, !id.contains(":") else { return nil }
        return .participant(indent: indent, createPrefix: createPrefix, kind: kind, rawID: id, config: "", label: label)
      }
      i += 1
    }
    guard findSequenceArrow(in: tail) == nil, !tail.contains(":") else { return nil }
    return .participant(indent: indent, createPrefix: createPrefix, kind: kind, rawID: tail, config: "", label: nil)
  }

  private static func findConfigStart(in chars: [Character]) -> Int? {
    var i = 0
    while i + 1 < chars.count {
      if matchesWordAs(chars, at: i) { return nil }
      if chars[i] == "@" && chars[i + 1] == "{" { return i }
      i += 1
    }
    return nil
  }

  private static func parseSequenceNote(indent: String, body: String, lower: String) -> SequenceLine? {
    guard lower.hasPrefix("note"),
          lower.dropFirst(4).first?.isWhitespace == true,
          let colonIdx = body.firstIndex(of: ":")
    else { return nil }
    let head = String(body[..<colonIdx])
    let message = String(body[body.index(after: colonIdx)...])
    guard findSequenceArrow(in: head) == nil else { return nil }

    let wsBeforeColon = trailingHorizontalWS(head)
    let trimmedHead = head.trimmingCharacters(in: .whitespaces)
    let afterNote = String(trimmedHead.dropFirst(4)).trimmingCharacters(in: .whitespaces)
    let afterNoteLower = afterNote.lowercased()

    let placementWord: String
    let actorsSlice: String
    if afterNoteLower.hasPrefix("left of"), afterNoteLower.dropFirst(7).first?.isWhitespace == true {
      placementWord = String(afterNote.prefix(7))
      actorsSlice = String(afterNote.dropFirst(7))
    } else if afterNoteLower.hasPrefix("right of"), afterNoteLower.dropFirst(8).first?.isWhitespace == true {
      placementWord = String(afterNote.prefix(8))
      actorsSlice = String(afterNote.dropFirst(8))
    } else if afterNoteLower.hasPrefix("over"), afterNoteLower.dropFirst(4).first?.isWhitespace == true {
      placementWord = String(afterNote.prefix(4))
      actorsSlice = String(afterNote.dropFirst(4))
    } else {
      return nil
    }
    let noteWord = String(trimmedHead.prefix(4))
    let actors = actorsSlice
      .split(separator: ",", omittingEmptySubsequences: true)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard !actors.isEmpty else { return nil }
    return .note(indent: indent, placement: "\(noteWord) \(placementWord)", actors: actors, wsBeforeColon: wsBeforeColon, message: message)
  }

  private static func parseSequenceMetadata(indent: String, body: String, lower: String) -> SequenceLine? {
    guard let colonIdx = body.firstIndex(of: ":") else { return nil }
    let head = String(body[..<colonIdx])
    guard findSequenceArrow(in: head) == nil else { return nil }
    for kw in ["links", "link", "properties", "details"] {
      if lower.hasPrefix(kw), lower.dropFirst(kw.count).first?.isWhitespace == true {
        let keyword = String(head.prefix(kw.count))
        let rawRest = String(head.dropFirst(kw.count))
        let wsBeforeColon = trailingHorizontalWS(rawRest)
        let actor = rawRest.trimmingCharacters(in: .whitespaces)
        guard !actor.isEmpty else { return nil }
        let rest = String(body[body.index(after: colonIdx)...])
        return .actorMetadata(indent: indent, keyword: keyword, actor: actor, wsBeforeColon: wsBeforeColon, rest: rest)
      }
    }
    return nil
  }

  private static func parseSequenceCommand(indent: String, body: String, lower: String) -> SequenceLine? {
    guard !body.contains(":"), findSequenceArrow(in: body) == nil else { return nil }
    for kw in ["activate", "deactivate", "destroy"] {
      if lower.hasPrefix(kw), lower.dropFirst(kw.count).first?.isWhitespace == true {
        let command = String(body.prefix(kw.count))
        let actor = String(body.dropFirst(kw.count)).trimmingCharacters(in: .whitespaces)
        guard !actor.isEmpty else { return nil }
        return .actorCommand(indent: indent, command: command, actor: actor)
      }
    }
    return nil
  }

  private static func parseSequenceArrowLine(indent: String, body: String) -> SequenceLine? {
    guard let colonIdx = body.firstIndex(of: ":") else { return nil }
    let head = String(body[..<colonIdx])
    let message = String(body[body.index(after: colonIdx)...])
    guard let match = findSequenceArrow(in: head) else { return nil }

    let leftFull = match.before
    let wsBeforeArrow = trailingHorizontalWS(leftFull)
    var fromSlice = leftFull.trimmingCharacters(in: .whitespaces)[...]
    var fromPrefixMod = ""
    if fromSlice.hasPrefix("()") {
      fromPrefixMod = "()"
      fromSlice = fromSlice.dropFirst(2)
    }
    var fromSuffixMod = ""
    if fromSlice.hasSuffix("()") {
      fromSuffixMod = "()"
      fromSlice = fromSlice.dropLast(2)
    }
    let from = fromSlice.trimmingCharacters(in: .whitespaces)
    guard !from.isEmpty else { return nil }

    let fromLower = from.lowercased()
    let firstWord = String(fromLower.prefix { $0.isLetter || $0 == "_" })
    var ambiguous: AmbiguousArrowKind = .none
    if sequenceRestOfLineKeywords.contains(firstWord) {
      let afterWord = fromLower.dropFirst(firstWord.count)
      if afterWord.first?.isWhitespace == true {
        return nil
      }
      if afterWord.isEmpty && !wsBeforeArrow.isEmpty && fromPrefixMod.isEmpty && fromSuffixMod.isEmpty {
        if sequenceBlockOpeners.contains(firstWord) {
          ambiguous = .blockOpener
        } else if let parents = SequenceBlockToken.dividerParents[firstWord] {
          ambiguous = .divider(parentBlocks: parents)
        } else {
          return nil
        }
      }
    }

    let rightFull = match.after
    let wsAfterArrow = String(rightFull.prefix { $0 == " " || $0 == "\t" })
    let wsBeforeColon = trailingHorizontalWS(rightFull)
    var targetSlice = rightFull.trimmingCharacters(in: .whitespaces)[...]

    var toPrefixMod = ""
    if let first = targetSlice.first, first == "+" || first == "-" {
      toPrefixMod.append(first)
      targetSlice = targetSlice.dropFirst()
      let extraWS = targetSlice.prefix { $0 == " " || $0 == "\t" }
      toPrefixMod.append(contentsOf: extraWS)
      targetSlice = targetSlice.dropFirst(extraWS.count)
    }
    if targetSlice.hasPrefix("()") {
      toPrefixMod.append("()")
      targetSlice = targetSlice.dropFirst(2)
    }

    var toSuffixMod = ""
    if targetSlice.hasSuffix("()") {
      toSuffixMod = "()"
      targetSlice = targetSlice.dropLast(2)
    }
    var relocatedMod = false
    if toPrefixMod.isEmpty, let last = targetSlice.last, (last == "+" || last == "-"), targetSlice.count > 1 {
      toPrefixMod = String(last)
      targetSlice = targetSlice.dropLast()
      relocatedMod = true
    }

    let to = targetSlice.trimmingCharacters(in: .whitespaces)
    guard !to.isEmpty,
          let firstTo = to.first,
          firstTo != "-", firstTo != ">", firstTo != "<"
    else { return nil }

    return .arrow(SequenceArrow(
      indent: indent,
      fromPrefixMod: fromPrefixMod,
      from: from,
      fromSuffixMod: fromSuffixMod,
      wsBeforeArrow: wsBeforeArrow,
      arrow: match.arrow,
      wsAfterArrow: wsAfterArrow,
      toPrefixMod: toPrefixMod,
      to: to,
      toSuffixMod: toSuffixMod,
      wsBeforeColon: wsBeforeColon,
      message: message,
      relocatedMod: relocatedMod,
      ambiguous: ambiguous
    ))
  }

  private struct SequenceArrowMatch {
    let before: String
    let arrow: String
    let after: String
  }

  private static func findSequenceArrow(in head: String) -> SequenceArrowMatch? {
    let chars = Array(head)
    for i in chars.indices {
      for arrow in sequenceArrows where chars[i...].starts(with: arrow) {
        let afterIdx = i + arrow.count
        let before = String(chars[0..<i]).trimmingCharacters(in: .whitespaces)
        let after = String(chars[afterIdx...]).trimmingCharacters(in: .whitespaces)
        var checkAfter = after[...]
        if let f = checkAfter.first, f == "+" || f == "-" { checkAfter = checkAfter.dropFirst() }
        let trimmedTarget = checkAfter.trimmingCharacters(in: .whitespaces)
        if !before.isEmpty,
           let targetFirst = trimmedTarget.first,
           targetFirst != "-", targetFirst != ">", targetFirst != "<" {
          return SequenceArrowMatch(
            before: String(chars[0..<i]),
            arrow: arrow,
            after: String(chars[afterIdx...])
          )
        }
      }
    }
    return nil
  }

  private static func escapeSequenceSemicolons(_ text: String) -> String {
    guard text.contains(";") else { return text }
    let chars = Array(text)
    var out = ""
    out.reserveCapacity(chars.count + 8)
    for i in chars.indices {
      if chars[i] == ";" && !isEntitySemicolon(chars, at: i) {
        out.append("#59;")
      } else {
        out.append(chars[i])
      }
    }
    return out
  }

  /// Recognizes Mermaid `#...;` character entities (`#59;`, `#quot;`), which
  /// Pele decodes before lexing; HTML `&amp;` is NOT recognized by Pele's sequence
  /// preprocessor and must escape its `;` to `#59;`.
  static func isEntitySemicolon(_ chars: [Character], at semicolonIndex: Int) -> Bool {
    guard semicolonIndex >= 2 else { return false }
    var j = semicolonIndex - 1
    var count = 0
    while j >= 0 && chars[j].isASCII && (chars[j].isLetter || chars[j].isNumber) && count < 12 {
      j -= 1
      count += 1
    }
    return count >= 1 && j >= 0 && chars[j] == "#"
  }
}