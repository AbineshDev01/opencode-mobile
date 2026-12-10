import Foundation

nonisolated extension MermaidRepair {
  private static let flowchartReservedNodePrefixes: Set<String> = [
    "end", "subgraph", "graph", "flowchart", "style", "class", "classDef", "linkStyle", "interpolate", "swimlane",
  ]

  private static let flowchartReservedExactNodes: Set<String> = [
    "call", "click", "href", "_self", "_blank", "_parent", "_top",
  ]

  private struct FlowchartContext {
    let explicitlyShapedIDs: Set<String>
    var usedIDs: Set<String>
    var aliases: [String: String] = [:]
    var labeledBareIDs = Set<String>()
    var subgraphCounter = 1

    mutating func alias(for rawID: String) -> String {
      if let existing = aliases[rawID] { return existing }
      let stem = String(rawID.map { $0.isLetter || $0.isNumber || $0 == "_" ? $0 : "_" })
      var candidate = "n_\(stem)"
      var n = 2
      while usedIDs.contains(candidate) || isFlowchartReservedNodeID(candidate) {
        candidate = "n_\(n)_\(stem)"
        n += 1
      }
      usedIDs.insert(candidate)
      aliases[rawID] = candidate
      return candidate
    }

    mutating func nextSubgraphID() -> String {
      while usedIDs.contains("sub_\(subgraphCounter)") {
        subgraphCounter += 1
      }
      let id = "sub_\(subgraphCounter)"
      usedIDs.insert(id)
      subgraphCounter += 1
      return id
    }
  }

  private static func isFlowchartReservedNodeID(_ id: String) -> Bool {
    guard !id.isEmpty else { return false }
    if flowchartReservedExactNodes.contains(id) { return true }
    let prefix = String(id.prefix { $0 != "-" })
    return flowchartReservedNodePrefixes.contains(prefix)
  }

  static func repairFlowchart(_ rawLines: [String], headerIndex: Int) -> String {
    let lines = coalesceFlowchartMultilineShapes(rawLines, from: headerIndex + 1)
    var ctx = makeFlowchartContext(lines: lines, headerIndex: headerIndex)
    var output: [String] = []
    output.reserveCapacity(lines.count)
    var passthrough = PassthroughBlockState()

    for (lineIdx, line) in lines.enumerated() {
      if lineIdx < headerIndex {
        output.append(line)
        continue
      }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if passthrough.shouldSkip(trimmed) {
        output.append(line)
        continue
      }
      let (codePart, trailingComment) = splitFlowchartComment(line)
      let repairedCode = repairFlowchartLineClauses(
        codePart,
        isHeaderLine: lineIdx == headerIndex,
        ctx: &ctx
      )
      output.append(repairedCode + trailingComment)
    }

    return output.joined(separator: "\n")
  }

  /// Joins lines where a node label bracket (`[...]`, `(...)`, `{...}`) opens on one
  /// line and closes on a subsequent line; leaves directives, `accDescr`, and unclosed syntax untouched.
  private static func coalesceFlowchartMultilineShapes(_ lines: [String], from startIndex: Int) -> [String] {
    guard startIndex < lines.count else { return lines }
    var out = Array(lines.prefix(startIndex))
    out.reserveCapacity(lines.count)
    var passthrough = PassthroughBlockState()
    var i = startIndex
    while i < lines.count {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if passthrough.shouldSkip(trimmed) || trimmed.hasPrefix("subgraph ") || trimmed == "subgraph" || trimmed == "end" {
        out.append(line)
        i += 1
        continue
      }
      let (codeOnly, _) = splitFlowchartComment(line)
      if unclosedFlowchartBracketBalance(in: codeOnly) > 0 {
        var combined = codeOnly
        var j = i + 1
        var closed = false
        while j < lines.count {
          let nextTrimmed = lines[j].trimmingCharacters(in: .whitespaces)
          if nextTrimmed == "end" || nextTrimmed == "subgraph" || nextTrimmed.hasPrefix("subgraph ") || nextTrimmed.hasPrefix("%%{") {
            break
          }
          let (nextCode, nextComment) = splitFlowchartComment(lines[j])
          combined += "\n" + nextCode
          if unclosedFlowchartBracketBalance(in: combined) == 0 {
            combined += nextComment
            closed = true
            break
          }
          j += 1
        }
        if closed {
          out.append(combined)
          i = j + 1
          continue
        }
      }
      out.append(line)
      i += 1
    }
    return out
  }

  private static func unclosedFlowchartBracketBalance(in text: String) -> Int {
    let chars = Array(text)
    var inQuotes = false
    var quoteSafeDepth = 0
    var rawDepth = 0
    for i in chars.indices {
      let ch = chars[i]
      switch ch {
      case "[", "(", "{": rawDepth += 1
      case "]", ")", "}": rawDepth = max(0, rawDepth - 1)
      default: break
      }
      if chars[i] == "\"" {
        inQuotes.toggle()
      } else if !inQuotes {
        switch ch {
        case "[", "(", "{": quoteSafeDepth += 1
        case "]", ")", "}": quoteSafeDepth = max(0, quoteSafeDepth - 1)
        default: break
        }
      }
    }
    if rawDepth == 0 { return 0 }
    return inQuotes ? max(1, quoteSafeDepth) : quoteSafeDepth
  }

  private static func makeFlowchartContext(lines: [String], headerIndex: Int) -> FlowchartContext {
    var usedIDs = Set<String>()
    var explicitlyShapedIDs = Set<String>()
    var passthrough = PassthroughBlockState()
    for idx in headerIndex..<lines.count {
      let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
      if passthrough.shouldSkip(trimmed) { continue }
      let (code, _) = splitFlowchartComment(lines[idx])
      let chars = Array(code)
      var i = 0
      var inQuotes = false
      var inPipe = false
      var bracketDepth = 0
      while i < chars.count {
        let ch = chars[i]
        if chars[i] == "\"" {
          inQuotes.toggle()
          i += 1
          continue
        }
        if !inQuotes {
          switch ch {
          case "[", "(", "{":
            bracketDepth += 1
            i += 1
            continue
          case "]", ")", "}":
            bracketDepth = max(0, bracketDepth - 1)
            i += 1
            continue
          case "|" where bracketDepth == 0:
            inPipe.toggle()
            i += 1
            continue
          default:
            break
          }
        }
        if !inQuotes && !inPipe && bracketDepth == 0 && (ch.isLetter || ch.isNumber || ch == "_") {
          let start = i
          i += 1
          while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_" || (chars[i] == "-" && i + 1 < chars.count && (chars[i + 1].isLetter || chars[i + 1].isNumber))) {
            i += 1
          }
          let word = String(chars[start..<i])
          usedIDs.insert(word)
          if isFlowchartReservedNodeID(word) {
            var k = i
            while k < chars.count && (chars[k] == " " || chars[k] == "\t") { k += 1 }
            let hasBracketShape = k < chars.count && (chars[k] == "[" || chars[k] == "(" || chars[k] == "{" || (k == i && chars[k] == ">"))
            let hasPropsShape = i + 1 < chars.count && chars[i] == "@" && chars[i + 1] == "{"
            if hasBracketShape || hasPropsShape {
              explicitlyShapedIDs.insert(word)
            }
          }
        } else {
          i += 1
        }
      }
    }
    return FlowchartContext(explicitlyShapedIDs: explicitlyShapedIDs, usedIDs: usedIDs)
  }

  /// Splits a trailing `%%` comment only when it sits at the end of `line` (no `\n` after it).
  private static func splitFlowchartComment(_ line: String) -> (String, String) {
    let chars = Array(line)
    var inQuotes = false
    for i in chars.indices {
      if chars[i] == "\"" {
        inQuotes.toggle()
      } else if !inQuotes && i + 1 < chars.count && chars[i] == "%" && chars[i + 1] == "%" {
        let tail = chars[i...]
        if !tail.contains("\n") {
          return (String(chars[0..<i]), String(tail))
        }
      }
    }
    return (line, "")
  }

  private static func repairFlowchartLineClauses(
    _ codePart: String,
    isHeaderLine: Bool,
    ctx: inout FlowchartContext
  ) -> String {
    let clauses = splitTopLevelFlowchartSemicolons(codePart)
    var built = ""
    built.reserveCapacity(codePart.count + 16)
    for (idx, item) in clauses.enumerated() {
      built.append(repairSingleFlowchartClause(item.clause, isHeaderClause: isHeaderLine && idx == 0, ctx: &ctx))
      if item.hasSemicolon { built.append(";") }
    }
    return built
  }

  private static func splitTopLevelFlowchartSemicolons(_ text: String) -> [(clause: String, hasSemicolon: Bool)] {
    guard text.contains(";") else { return [(text, false)] }
    let chars = Array(text)
    var result: [(String, Bool)] = []
    var start = 0
    var inQuotes = false
    var inPipe = false
    var bracketDepth = 0

    for i in chars.indices {
      let ch = chars[i]
      if chars[i] == "\"" {
        inQuotes.toggle()
      } else if !inQuotes {
        switch ch {
        case "[", "(", "{":
          bracketDepth += 1
        case "]", ")", "}":
          bracketDepth = max(0, bracketDepth - 1)
        case "|" where bracketDepth == 0:
          inPipe.toggle()
        case ";" where bracketDepth == 0 && !inPipe && !isEntitySemicolon(chars, at: i):
          result.append((String(chars[start..<i]), true))
          start = i + 1
        default:
          break
        }
      }
    }
    result.append((String(chars[start...]), false))
    return result
  }

  private static func repairSingleFlowchartClause(
    _ clause: String,
    isHeaderClause: Bool,
    ctx: inout FlowchartContext
  ) -> String {
    if isHeaderClause { return clause }
    let leadWS = String(clause.prefix { $0 == " " || $0 == "\t" })
    let tailWS = trailingHorizontalWS(clause)
    let trimmed = clause.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty, trimmed != "end" else { return clause }

    if trimmed == "subgraph" || trimmed.hasPrefix("subgraph ") || trimmed.hasPrefix("subgraph\t") || trimmed.hasPrefix("subgraph[") || trimmed.hasPrefix("subgraph\"") {
      return leadWS + repairSubgraphClause(trimmed, ctx: &ctx) + tailWS
    }
    for passthrough in ["direction ", "direction\t", "classDef ", "classDef\t", "linkStyle ", "linkStyle\t"] {
      if trimmed.hasPrefix(passthrough) { return clause }
    }
    for keyword in ["style", "class", "click"] where isFlowchartTargetDirective(trimmed, keyword: keyword) {
      return leadWS + repairFlowchartTargetDirective(trimmed, keyword: keyword, ctx: &ctx) + tailWS
    }
    return repairFlowchartVerticesAndEdges(clause, ctx: &ctx)
  }

  private static func repairSubgraphClause(_ trimmed: String, ctx: inout FlowchartContext) -> String {
    let rest = String(trimmed.dropFirst("subgraph".count)).trimmingCharacters(in: .whitespaces)
    guard !rest.isEmpty else { return trimmed }

    if let alreadyQuoted = fixAlreadyQuoted(rest) {
      return "subgraph \(alreadyQuoted)"
    }

    let chars = Array(rest)
    var idEnd = 0
    while idEnd < chars.count && isFlowchartSimpleIDChar(chars[idEnd]) { idEnd += 1 }
    if idEnd > 0 {
      var wsEnd = idEnd
      while wsEnd < chars.count && (chars[wsEnd] == " " || chars[wsEnd] == "\t") { wsEnd += 1 }
      if wsEnd < chars.count && chars[wsEnd] == "[" && chars.last == "]" {
        let rawID = String(chars[0..<idEnd])
        let fixedID = (isFlowchartReservedNodeID(rawID) || rawID == "default") ? ctx.alias(for: rawID) : rawID
        let inner = String(chars[(wsEnd + 1)..<(chars.count - 1)])
        let fixedInner = repairFlowchartLabelText(inner, forceQuoteForSlashes: true)
        return "subgraph \(fixedID)[\(fixedInner)]"
      }
    }

    if isFlowchartReservedNodeID(rest) || rest == "default" {
      let subAlias = ctx.alias(for: rest)
      return "subgraph \(subAlias)[\"\(escapeFlowchartQuotes(rest))\"]"
    }
    let hasReservedWord = rest.split(whereSeparator: \.isWhitespace).contains {
      let token = String($0)
      return isFlowchartReservedNodeID(token) || token == "default"
    }
    if hasReservedWord || rest.contains(where: isSubgraphHostileChar) || containsFlowchartLinkToken(chars) {
      let subID = ctx.nextSubgraphID()
      return "subgraph \(subID)[\"\(escapeFlowchartQuotes(rest))\"]"
    }
    return trimmed
  }

  private static func containsFlowchartLinkToken(_ chars: [Character]) -> Bool {
    for i in chars.indices {
      if matchFlowchartRawLink(chars, at: i, allowLeadingEndpoint: false) != nil { return true }
    }
    return false
  }

  /// Distinguishes `click nodeId "https://..."` from a vertex named `click` (`click --> B` or `click [Label] --> B`).
  private static func isFlowchartTargetDirective(_ trimmed: String, keyword: String) -> Bool {
    guard trimmed.hasPrefix("\(keyword) ") || trimmed.hasPrefix("\(keyword)\t") else { return false }
    let after = Array(trimmed.dropFirst(keyword.count).drop { $0 == " " || $0 == "\t" })
    guard let first = after.first else { return false }
    if first == "&" || first == "[" || first == "(" || first == "{" || first == ">" || first == ":" || first == "@" {
      return false
    }
    return matchFlowchartDirectLink(after, at: 0, allowLeadingEndpoint: true) == nil
      && matchFlowchartInlineEdge(after, at: 0, allowLeadingEndpoint: true) == nil
  }

  private static func repairFlowchartTargetDirective(_ trimmed: String, keyword: String, ctx: inout FlowchartContext) -> String {
    let afterKeyword = String(trimmed.dropFirst(keyword.count))
    let ws = String(afterKeyword.prefix { $0 == " " || $0 == "\t" })
    let body = String(afterKeyword.dropFirst(ws.count))
    let targetPart = String(body.prefix { !$0.isWhitespace })
    let remainder = String(body.dropFirst(targetPart.count))
    let replacedTargets = targetPart
      .split(separator: ",", omittingEmptySubsequences: false)
      .map { token -> String in
        let raw = String(token)
        return isFlowchartReservedNodeID(raw) ? ctx.alias(for: raw) : raw
      }
      .joined(separator: ",")
    return "\(keyword)\(ws)\(replacedTargets)\(remainder)"
  }

  private static func repairFlowchartVerticesAndEdges(_ clause: String, ctx: inout FlowchartContext) -> String {
    let chars = Array(clause)
    var out = ""
    out.reserveCapacity(chars.count + 24)
    var i = 0
    var expectingLink = false

    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace {
        out.append(ch)
        i += 1
        continue
      }
      if ch == "&" {
        out.append("&")
        expectingLink = false
        i += 1
        continue
      }

      if let inlineEdge = matchFlowchartInlineEdge(chars, at: i, allowLeadingEndpoint: expectingLink) {
        out.append(inlineEdge.rendered)
        expectingLink = false
        i = inlineEdge.nextIndex
        continue
      }

      if let directLink = matchFlowchartDirectLink(chars, at: i, allowLeadingEndpoint: expectingLink) {
        out.append(directLink.link)
        i = directLink.nextIndex
        expectingLink = false
        var wsEnd = i
        while wsEnd < chars.count && (chars[wsEnd] == " " || chars[wsEnd] == "\t") { wsEnd += 1 }
        if wsEnd < chars.count && chars[wsEnd] == "|",
           let closePipe = findClosingPipe(chars, from: wsEnd + 1) {
          out.append(String(chars[i...wsEnd]))
          let rawEdgeLabel = String(chars[(wsEnd + 1)..<closePipe])
          out.append(repairFlowchartEdgeLabel(rawEdgeLabel))
          out.append("|")
          i = closePipe + 1
        }
        continue
      }

      if ch == "\"" {
        if let closeQuote = findClosingQuote(chars, from: i + 1) {
          out.append(String(chars[i...closeQuote]))
          i = closeQuote + 1
        } else {
          out.append(String(chars[i...]))
          break
        }
        continue
      }

      let idEnd = scanFlowchartNodeID(chars, from: i)
      if idEnd == i {
        out.append(ch)
        i += 1
        continue
      }

      let rawID = String(chars[i..<idEnd])
      var wsEnd = idEnd
      while wsEnd < chars.count && (chars[wsEnd] == " " || chars[wsEnd] == "\t") { wsEnd += 1 }

      let shapeStart: Int?
      if idEnd < chars.count && (chars[idEnd] == "[" || chars[idEnd] == "(" || chars[idEnd] == "{" || chars[idEnd] == ">") {
        shapeStart = idEnd
      } else if wsEnd > idEnd && wsEnd < chars.count && (chars[wsEnd] == "[" || chars[wsEnd] == "(" || chars[wsEnd] == "{") {
        shapeStart = wsEnd
      } else {
        shapeStart = nil
      }

      let shape = shapeStart.flatMap { scanFlowchartNodeShape(chars, at: $0) }
      let hasPropsAt = idEnd + 1 < chars.count && chars[idEnd] == "@" && chars[idEnd + 1] == "{"

      if isFlowchartReservedNodeID(rawID) {
        let resolved = ctx.alias(for: rawID)
        if shape != nil || hasPropsAt || ctx.explicitlyShapedIDs.contains(rawID) || ctx.labeledBareIDs.contains(rawID) {
          out.append(resolved)
        } else {
          ctx.labeledBareIDs.insert(rawID)
          out.append("\(resolved)[\"\(escapeFlowchartQuotes(rawID))\"]")
        }
      } else {
        out.append(rawID)
      }

      var pos = idEnd
      if let shape {
        let repairedInner = repairFlowchartNodeLabel(openDelim: shape.open, inner: shape.inner)
        out.append(shape.open)
        out.append(repairedInner)
        out.append(shape.close)
        pos = shape.nextIndex
      }

      let modEnd = scanPostVertexModifiers(chars, from: pos)
      if modEnd > pos {
        out.append(String(chars[pos..<modEnd]))
        pos = modEnd
      }

      expectingLink = true
      i = pos
    }

    return out
  }

  private static func isFlowchartSimpleIDChar(_ ch: Character) -> Bool {
    ch.isLetter || ch.isNumber || ch == "_" || ch == "-"
  }

  private static func scanFlowchartNodeID(_ chars: [Character], from start: Int) -> Int {
    var i = start
    while i < chars.count {
      let ch = chars[i]
      if ch.isWhitespace || ch == "[" || ch == "]" || ch == "(" || ch == ")" || ch == "{" || ch == "}" || ch == "|" || ch == ">" || ch == "<" || ch == "&" || ch == ";" || ch == "\"" || ch == "," {
        break
      }
      if ch == ":" && i + 2 < chars.count && chars[i + 1] == ":" && chars[i + 2] == ":" {
        break
      }
      if ch == "@" {
        if i + 1 < chars.count && chars[i + 1] == "{" { break }
        if matchFlowchartRawLink(chars, at: i + 1, allowLeadingEndpoint: true) != nil
            || matchFlowchartRawInlineEdge(chars, at: i + 1, allowLeadingEndpoint: true) != nil {
          break
        }
      }
      if i > start {
        if matchFlowchartRawLink(chars, at: i, allowLeadingEndpoint: false) != nil
            || matchFlowchartRawInlineEdge(chars, at: i, allowLeadingEndpoint: false) != nil {
          break
        }
      }
      i += 1
    }
    return i
  }

  // MARK: Flowchart Links & Edge Labels

  private static func isFlowchartArrowhead(_ ch: Character) -> Bool {
    ch == ">" || ch == "x" || ch == "o"
  }

  private static func scanRepeatedLinkStroke(
    _ chars: [Character],
    from index: Int,
    stroke: Character,
    allowArrowhead: Bool
  ) -> Int? {
    guard index + 1 < chars.count, chars[index] == stroke, chars[index + 1] == stroke else { return nil }
    var end = index + 2
    while end < chars.count && chars[end] == stroke { end += 1 }
    if allowArrowhead && end < chars.count && isFlowchartArrowhead(chars[end]) {
      return end + 1
    }
    return end - index >= 3 ? end : nil
  }

  private static func scanFlowchartStrokeEnd(
    _ chars: [Character],
    from index: Int,
    kind: Character,
    allowBareDot: Bool = false
  ) -> Int? {
    switch kind {
    case "-", "=":
      return scanRepeatedLinkStroke(chars, from: index, stroke: kind, allowArrowhead: true)
    case "~":
      return scanRepeatedLinkStroke(chars, from: index, stroke: "~", allowArrowhead: false)
    case ".":
      var pos = index
      if pos < chars.count && chars[pos] == "-" {
        pos += 1
      } else if !allowBareDot {
        return nil
      }
      guard pos < chars.count, chars[pos] == "." else { return nil }
      while pos < chars.count && chars[pos] == "." { pos += 1 }
      guard pos < chars.count, chars[pos] == "-" else { return nil }
      pos += 1
      if pos < chars.count && isFlowchartArrowhead(chars[pos]) { pos += 1 }
      return pos
    default:
      return nil
    }
  }

  private static func skipLeadingLinkEndpoint(_ chars: [Character], at start: Int, allowLeadingEndpoint: Bool) -> Int {
    guard start + 2 < chars.count,
          chars[start] == "<" || (allowLeadingEndpoint && (chars[start] == "o" || chars[start] == "x"))
    else { return start }
    let c1 = chars[start + 1], c2 = chars[start + 2]
    return ((c1 == "-" && (c2 == "-" || c2 == ".")) || (c1 == "=" && c2 == "=")) ? start + 1 : start
  }

  private static func matchWithOptionalEdgeID(
    _ chars: [Character],
    at start: Int,
    allowLeadingEndpoint: Bool,
    rawMatcher: ([Character], Int, Bool) -> (text: String, nextIndex: Int)?
  ) -> (text: String, nextIndex: Int)? {
    if allowLeadingEndpoint {
      var p = start
      while p < chars.count && isFlowchartSimpleIDChar(chars[p]) { p += 1 }
      if p > start && p < chars.count && chars[p] == "@",
         let raw = rawMatcher(chars, p + 1, true) {
        return (String(chars[start...p]) + raw.text, raw.nextIndex)
      }
    }
    return rawMatcher(chars, start, allowLeadingEndpoint)
  }

  private static func matchFlowchartDirectLink(
    _ chars: [Character],
    at start: Int,
    allowLeadingEndpoint: Bool
  ) -> (link: String, nextIndex: Int)? {
    matchWithOptionalEdgeID(chars, at: start, allowLeadingEndpoint: allowLeadingEndpoint, rawMatcher: matchFlowchartRawLink)
      .map { ($0.text, $0.nextIndex) }
  }

  private static func matchFlowchartRawLink(
    _ chars: [Character],
    at start: Int,
    allowLeadingEndpoint: Bool
  ) -> (text: String, nextIndex: Int)? {
    let i = skipLeadingLinkEndpoint(chars, at: start, allowLeadingEndpoint: allowLeadingEndpoint)
    guard i + 1 < chars.count else { return nil }
    let kind: Character = (chars[i] == "-" && chars[i + 1] == ".") ? "." : chars[i]
    guard kind == "-" || kind == "." || kind == "=" || kind == "~",
          let end = scanFlowchartStrokeEnd(chars, from: i, kind: kind)
    else { return nil }
    return (String(chars[start..<end]), end)
  }

  private static func matchFlowchartInlineEdge(
    _ chars: [Character],
    at start: Int,
    allowLeadingEndpoint: Bool
  ) -> (rendered: String, nextIndex: Int)? {
    matchWithOptionalEdgeID(chars, at: start, allowLeadingEndpoint: allowLeadingEndpoint, rawMatcher: matchFlowchartRawInlineEdge)
      .map { ($0.text, $0.nextIndex) }
  }

  private static func matchFlowchartRawInlineEdge(
    _ chars: [Character],
    at start: Int,
    allowLeadingEndpoint: Bool
  ) -> (text: String, nextIndex: Int)? {
    let s = skipLeadingLinkEndpoint(chars, at: start, allowLeadingEndpoint: allowLeadingEndpoint)
    guard s + 2 < chars.count else { return nil }
    let c0 = chars[s], c1 = chars[s + 1], c2 = chars[s + 2]

    let kind: Character
    if c0 == "-" && c1 == "-" && c2 != "-" && !isFlowchartArrowhead(c2) {
      kind = "-"
    } else if c0 == "-" && c1 == "." && c2 != "-" && c2 != "." {
      kind = "."
    } else if c0 == "=" && c1 == "=" && c2 != "=" && !isFlowchartArrowhead(c2) {
      kind = "="
    } else {
      return nil
    }

    let labelStart = s + 2
    let openToken = String(chars[start..<(s + 2)])
    var i = labelStart
    var inQuotes = false
    var firstUnclosedQuoteCloser: (index: Int, closer: (token: String, nextIndex: Int))?

    while i < chars.count {
      if chars[i] == "\"" {
        inQuotes.toggle()
        if !inQuotes { firstUnclosedQuoteCloser = nil }
        i += 1
        continue
      }
      if let closer = matchInlineEdgeCloser(chars, at: i, kind: kind) {
        if !inQuotes {
          return formatInlineEdge(chars, openToken: openToken, labelStart: labelStart, closeIndex: i, closer: closer, kind: kind)
        } else if firstUnclosedQuoteCloser == nil {
          firstUnclosedQuoteCloser = (i, closer)
        }
      }
      i += 1
    }
    if inQuotes, let fallback = firstUnclosedQuoteCloser {
      return formatInlineEdge(chars, openToken: openToken, labelStart: labelStart, closeIndex: fallback.index, closer: fallback.closer, kind: kind)
    }
    return nil
  }

  private static func formatInlineEdge(
    _ chars: [Character],
    openToken: String,
    labelStart: Int,
    closeIndex: Int,
    closer: (token: String, nextIndex: Int),
    kind: Character
  ) -> (text: String, nextIndex: Int)? {
    let rawLabel = String(chars[labelStart..<closeIndex])
    let leadWS = String(rawLabel.prefix { $0 == " " || $0 == "\t" })
    let tailWS = trailingHorizontalWS(rawLabel)
    let trimmed = rawLabel.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    let kindHostile = (kind == "." && trimmed.contains("."))
      || (kind == "=" && trimmed.contains("="))
      || (kind == "-" && trimmed.contains("--"))
    let fixed = repairFlowchartLabelText(trimmed, forceQuote: kindHostile)
    let padLead = leadWS.isEmpty ? " " : leadWS
    let padTail = tailWS.isEmpty ? " " : tailWS
    return ("\(openToken)\(padLead)\(fixed)\(padTail)\(closer.token)", closer.nextIndex)
  }

  private static func matchInlineEdgeCloser(
    _ chars: [Character],
    at index: Int,
    kind: Character
  ) -> (token: String, nextIndex: Int)? {
    scanFlowchartStrokeEnd(chars, from: index, kind: kind, allowBareDot: true)
      .map { (String(chars[index..<$0]), $0) }
  }

  private static func findClosingPipe(_ chars: [Character], from start: Int) -> Int? {
    var i = start
    var inQuotes = false
    var firstRawPipe: Int?
    while i < chars.count {
      if chars[i] == "|" && firstRawPipe == nil {
        firstRawPipe = i
      }
      if chars[i] == "\"" {
        inQuotes.toggle()
      } else if !inQuotes && chars[i] == "|" {
        // Only fall back to `raw` when an unclosed inner quote leaked across a subsequent edge (`| B -->|`),
        // never when `|` sits cleanly inside `"a | b"`.
        if let raw = firstRawPipe, raw < i, containsFlowchartLinkToken(Array(chars[(raw + 1)..<i])) {
          return raw
        }
        return i
      }
      i += 1
    }
    return firstRawPipe
  }

  private static func repairFlowchartEdgeLabel(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return raw }
    if let alreadyQuoted = fixAlreadyQuoted(trimmed) { return alreadyQuoted }
    guard raw.contains(where: isSubgraphHostileChar) else { return raw }
    return "\"\(escapeFlowchartQuotes(trimmed))\""
  }

  // MARK: Flowchart Node Shapes & Label Quoting

  private struct FlowchartShape {
    let open: String
    let inner: String
    let close: String
    let nextIndex: Int
  }

  private static func scanFlowchartNodeShape(_ chars: [Character], at start: Int) -> FlowchartShape? {
    guard start < chars.count else { return nil }
    let opener = chars[start]

    if opener == ">" {
      guard let closeIdx = findShapeClosingIndex(chars, openIndex: start, openChar: nil, closeChar: "]") else {
        return nil
      }
      return FlowchartShape(
        open: ">",
        inner: String(chars[(start + 1)..<closeIdx]),
        close: "]",
        nextIndex: closeIdx + 1
      )
    }

    let closeChar: Character
    switch opener {
    case "[": closeChar = "]"
    case "(": closeChar = ")"
    case "{": closeChar = "}"
    default: return nil
    }

    guard let outerClose = findShapeClosingIndex(chars, openIndex: start, openChar: opener, closeChar: closeChar) else {
      return nil
    }

    let fullSlice = Array(chars[start...outerClose])
    for (cOpen, cClose) in compoundShapeDelimiters where fullSlice.count >= cOpen.count + cClose.count {
      if fullSlice.starts(with: Array(cOpen)) && fullSlice.suffix(cClose.count).elementsEqual(Array(cClose)) {
        let interior = Array(fullSlice.dropFirst(cOpen.count).dropLast(cClose.count))
        if isValidCompoundInterior(interior, innerOpen: cOpen.last!, innerClose: cClose.first!) {
          return FlowchartShape(open: cOpen, inner: String(interior), close: cClose, nextIndex: outerClose + 1)
        }
      }
    }

    return FlowchartShape(
      open: String(opener),
      inner: String(chars[(start + 1)..<outerClose]),
      close: String(closeChar),
      nextIndex: outerClose + 1
    )
  }

  private static let compoundShapeDelimiters: [(String, String)] = [
    ("(((", ")))"),
    ("((", "))"),
    ("([", "])"),
    ("(-", "-)"),
    ("[[", "]]"),
    ("[(", ")]"),
    ("{{", "}}"),
    ("[/", "/]"),
    ("[\\", "\\]"),
    ("[/", "\\]"),
    ("[\\", "/]"),
  ]

  /// Rejects false-positive outer pairs like `D[(1) First (2)]` or `E((a) + (b))`
  /// where the inner bracket closes early (`depth < 0`) and reopens at the end,
  /// while preserving genuine compound shapes like `A([1) Start job])` or `A[/1) Read/]`.
  private static func isValidCompoundInterior(
    _ interior: [Character],
    innerOpen: Character,
    innerClose: Character
  ) -> Bool {
    guard innerOpen == "[" || innerOpen == "(" || innerOpen == "{" else { return true }
    var depth = 0
    var closedOuterEarly = false
    var inQuotes = false
    for i in interior.indices {
      let ch = interior[i]
      if ch == "\"" {
        inQuotes.toggle()
        continue
      }
      guard !inQuotes else { continue }
      if ch == innerOpen {
        if closedOuterEarly { return false }
        depth += 1
      } else if ch == innerClose {
        depth -= 1
        if depth < 0 {
          closedOuterEarly = true
          depth = 0
        }
      }
    }
    return !closedOuterEarly
  }

  /// Finds the outer closing delimiter of a node shape, handling balanced nested
  /// brackets, cleanly quoted interiors (`A["arr[0] --> arr[1]"]`), unbalanced inner
  /// brackets (`A[Range [0, 1)]`), and odd inner quotes (`A[12" pipe] --> B[24" pipe]`).
  private static func findShapeClosingIndex(
    _ chars: [Character],
    openIndex: Int,
    openChar: Character?,
    closeChar: Character
  ) -> Int? {
    let firstUnquotedBoundaryClose = findFirstBoundaryClose(chars, from: openIndex + 1, closeChar: closeChar, respectQuotes: false)
    let unquotedClose = openChar
      .flatMap { findBalancedClose(chars, openIndex: openIndex, openChar: $0, closeChar: closeChar, respectQuotes: false) }
      .flatMap { isValidPostVertexBoundary(chars, after: $0 + 1) ? $0 : nil }
      ?? firstUnquotedBoundaryClose
    let balanced = openChar
      .flatMap { findBalancedClose(chars, openIndex: openIndex, openChar: $0, closeChar: closeChar, respectQuotes: true) }
      .flatMap { isValidPostVertexBoundary(chars, after: $0 + 1) ? $0 : nil }
    guard let preferred = balanced ?? findFirstBoundaryClose(chars, from: openIndex + 1, closeChar: closeChar, respectQuotes: true) else {
      return unquotedClose
    }
    if isCleanlySingleQuotedShape(chars, openIndex: openIndex, closeIndex: preferred) {
      return preferred
    }
    if let rawClose = unquotedClose,
       rawClose < preferred,
       hasExplicitEdgeOrSeparator(chars, after: rawClose + 1) {
      return rawClose
    }
    return preferred
  }

  /// True when the label inside `openIndex...closeIndex` (after stripping any compound shape
  /// delimiters) starts with `"` and closes on its final `"`, with no unescaped `"` in between.
  private static func isCleanlySingleQuotedShape(_ chars: [Character], openIndex: Int, closeIndex: Int) -> Bool {
    let fullSlice = Array(chars[openIndex...closeIndex])
    var interiorSlice = Array(chars[(openIndex + 1)..<closeIndex])
    for (cOpen, cClose) in compoundShapeDelimiters where fullSlice.count >= cOpen.count + cClose.count {
      if fullSlice.starts(with: Array(cOpen)) && fullSlice.suffix(cClose.count).elementsEqual(Array(cClose)) {
        interiorSlice = Array(fullSlice.dropFirst(cOpen.count).dropLast(cClose.count))
        break
      }
    }
    var firstNonWS = 0
    while firstNonWS < interiorSlice.count && interiorSlice[firstNonWS].isWhitespace { firstNonWS += 1 }
    var lastNonWS = interiorSlice.count - 1
    while lastNonWS > firstNonWS && interiorSlice[lastNonWS].isWhitespace { lastNonWS -= 1 }
    guard lastNonWS > firstNonWS, interiorSlice[firstNonWS] == "\"", interiorSlice[lastNonWS] == "\"" else {
      return false
    }
    return findClosingQuote(interiorSlice, from: firstNonWS + 1) == lastNonWS
  }

  private static func findFirstBoundaryClose(
    _ chars: [Character],
    from start: Int,
    closeChar: Character,
    respectQuotes: Bool
  ) -> Int? {
    var i = start
    var inQuotes = false
    while i < chars.count {
      if respectQuotes && chars[i] == "\"" {
        inQuotes.toggle()
      } else if (!respectQuotes || !inQuotes) && chars[i] == closeChar && isValidPostVertexBoundary(chars, after: i + 1) {
        return i
      }
      i += 1
    }
    return nil
  }

  private static func hasExplicitEdgeOrSeparator(_ chars: [Character], after index: Int) -> Bool {
    let i = skipPostVertexModifiersAndSpaces(chars, from: index)
    return i < chars.count && isEdgeOrSeparatorAt(chars, index: i)
  }

  private static func isValidPostVertexBoundary(_ chars: [Character], after index: Int) -> Bool {
    let i = skipPostVertexModifiersAndSpaces(chars, from: index)
    return i >= chars.count || isEdgeOrSeparatorAt(chars, index: i)
  }

  private static func isEdgeOrSeparatorAt(_ chars: [Character], index: Int) -> Bool {
    chars[index] == "&"
      || chars[index] == ";"
      || matchFlowchartDirectLink(chars, at: index, allowLeadingEndpoint: true) != nil
      || matchFlowchartInlineEdge(chars, at: index, allowLeadingEndpoint: true) != nil
  }

  private static func findBalancedClose(
    _ chars: [Character],
    openIndex: Int,
    openChar: Character,
    closeChar: Character,
    respectQuotes: Bool = true
  ) -> Int? {
    var depth = 1
    let start = openIndex + 1
    var i = start
    var inQuotes = false
    while i < chars.count {
      let ch = chars[i]
      if respectQuotes && chars[i] == "\"" {
        inQuotes.toggle()
      } else if !respectQuotes || !inQuotes {
        if ch == openChar {
          depth += 1
        } else if ch == closeChar {
          depth -= 1
          if depth == 0 { return i }
        }
      }
      i += 1
    }
    return nil
  }

  private static func scanPostVertexModifiers(_ chars: [Character], from index: Int) -> Int {
    var i = index
    if i + 1 < chars.count && chars[i] == "@" && chars[i + 1] == "{",
       let closeProps = findBalancedClose(chars, openIndex: i + 1, openChar: "{", closeChar: "}") {
      i = closeProps + 1
    }
    if i + 2 < chars.count && chars[i] == ":" && chars[i + 1] == ":" && chars[i + 2] == ":" {
      i += 3
      while i < chars.count && isFlowchartSimpleIDChar(chars[i]) { i += 1 }
    }
    return i
  }

  private static func skipPostVertexModifiersAndSpaces(_ chars: [Character], from index: Int) -> Int {
    var i = scanPostVertexModifiers(chars, from: index)
    while i < chars.count && (chars[i] == " " || chars[i] == "\t") { i += 1 }
    return i
  }

  private static func findClosingQuote(_ chars: [Character], from start: Int) -> Int? {
    chars[start...].firstIndex(of: "\"")
  }

  private static func repairFlowchartNodeLabel(openDelim: String, inner: String) -> String {
    let slashShape = openDelim == "[/" || openDelim == "[\\"
    let ambiguousLeading: Bool
    switch openDelim {
    case "[":
      ambiguousLeading = inner.first == "/" || inner.first == "\\" || inner.first == "(" || inner.first == "["
    case "(":
      ambiguousLeading = inner.first == "(" || inner.first == "[" || inner.first == "-"
    case "{":
      ambiguousLeading = inner.first == "{"
    default:
      ambiguousLeading = false
    }
    return repairFlowchartLabelText(inner, forceQuote: ambiguousLeading, forceQuoteForSlashes: slashShape)
  }

  private static func repairFlowchartLabelText(
    _ inner: String,
    forceQuote: Bool = false,
    forceQuoteForSlashes: Bool = false
  ) -> String {
    let trimmed = inner.trimmingCharacters(in: .whitespaces)
    if let alreadyQuoted = fixAlreadyQuoted(trimmed) {
      return alreadyQuoted
    }
    let needsQuotes = forceQuote
      || inner.contains(where: isFlowchartLabelHostileChar)
      || (forceQuoteForSlashes && (inner.contains("/") || inner.contains("\\")))
    guard needsQuotes else { return inner }
    return "\"\(escapeFlowchartQuotes(inner))\""
  }

  private static func isFlowchartLabelHostileChar(_ ch: Character) -> Bool {
    switch ch {
    case "(", ")", "[", "]", "{", "}", "|", "\"", "@", ":", "<", ">", ";":
      true
    default:
      false
    }
  }

  private static func isSubgraphHostileChar(_ ch: Character) -> Bool {
    isFlowchartLabelHostileChar(ch) || ch == "/" || ch == "\\" || ch == "," || ch == "=" || ch == "~"
  }

  /// Converts inner quotes to `#quot;`, consuming an escaping backslash only when
  /// the preceding backslash run has odd length (`\"` -> `#quot;`, `\\"` -> `\\#quot;`).
  private static func escapeFlowchartQuotes(_ text: String) -> String {
    guard text.contains("\"") else { return text }
    let chars = Array(text)
    var out = ""
    out.reserveCapacity(chars.count + 12)
    var i = 0
    while i < chars.count {
      if chars[i] == "\\" {
        let runStart = i
        while i < chars.count && chars[i] == "\\" { i += 1 }
        let runLen = i - runStart
        if i < chars.count && chars[i] == "\"" {
          let keepSlashes = runLen.isMultiple(of: 2) ? runLen : (runLen - 1)
          if keepSlashes > 0 { out.append(String(repeating: "\\", count: keepSlashes)) }
          out.append("#quot;")
          i += 1
        } else {
          out.append(String(repeating: "\\", count: runLen))
        }
      } else if chars[i] == "\"" {
        out.append("#quot;")
        i += 1
      } else {
        out.append(chars[i])
        i += 1
      }
    }
    return out
  }

  /// Returns the normalized quoted string when `trimmed` is already wrapped in `"..."`
  /// (escaping inner `\"` / `"` as `#quot;`, except inside `` "`...`" `` markdown strings).
  private static func fixAlreadyQuoted(_ trimmed: String) -> String? {
    guard trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" else { return nil }
    let interior = String(trimmed.dropFirst().dropLast())
    if interior.first == "`" && interior.last == "`" { return trimmed }
    guard interior.contains("\"") else { return trimmed }
    return "\"\(escapeFlowchartQuotes(interior))\""
  }
}