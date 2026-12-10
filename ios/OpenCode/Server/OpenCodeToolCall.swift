import CryptoKit
import Foundation
import Synchronization

nonisolated enum OpenCodeJSONValue: Hashable, Codable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([Self])
  case object([String: Self])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(String.self) { self = .string(value) }
    else if let value = try? container.decode(Bool.self) { self = .bool(value) }
    else if let value = try? container.decode(Double.self) { self = .number(value) }
    else if let value = try? container.decode([String: Self].self) { self = .object(value) }
    else if let value = try? container.decode([Self].self) { self = .array(value) }
    else if container.decodeNil() { self = .null }
    else { self = .object(try container.decode([String: Self].self)) }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case let .bool(value): try container.encode(value)
    case let .number(value): try container.encode(value)
    case let .string(value): try container.encode(value)
    case let .array(value): try container.encode(value)
    case let .object(value): try container.encode(value)
    }
  }

  var object: [String: Self]? {
    guard case let .object(value) = self else { return nil }
    return value
  }

  var string: String? {
    guard case let .string(value) = self else { return nil }
    return value
  }

  var displayText: String {
    switch self {
    case .null: "null"
    case let .bool(value): value.description
    case let .number(value): value.formatted()
    case let .string(value): value
    case .array, .object:
      (try? String(data: JSONEncoder.pretty.encode(self), encoding: .utf8)) ?? ""
    }
  }

  /// One-line JSON for structured tool arguments.
  var compactText: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? String(data: encoder.encode(self), encoding: .utf8)) ?? displayText
  }

  func needsBounding(stringLimit: Int, collectionLimit: Int) -> Bool {
    switch self {
    case .null, .bool, .number: return false
    case let .string(value):
      guard value.utf8.count > stringLimit,
            let end = value.index(value.startIndex, offsetBy: stringLimit, limitedBy: value.endIndex)
      else { return false }
      return end < value.endIndex
    case let .array(values):
      return values.count > collectionLimit || values.contains { $0.needsBounding(stringLimit: stringLimit, collectionLimit: collectionLimit) }
    case let .object(values):
      return values.count > collectionLimit || values.values.contains { $0.needsBounding(stringLimit: stringLimit, collectionLimit: collectionLimit) }
    }
  }

  func bounded(stringLimit: Int = 20_000, collectionLimit: Int = 100) -> Self {
    guard needsBounding(stringLimit: stringLimit, collectionLimit: collectionLimit) else { return self }
    func bound(_ value: Self) -> Self { value.bounded(stringLimit: stringLimit, collectionLimit: collectionLimit) }
    switch self {
    case let .string(value): return .string(value.bounded(to: stringLimit))
    case let .array(values) where values.count <= collectionLimit: return .array(values.map(bound))
    case let .array(values): return .array(values.prefix(collectionLimit).map(bound))
    case let .object(values) where values.count <= collectionLimit: return .object(values.mapValues(bound))
    case let .object(values):
      // Keep a deterministic subset: the first keys in sorted order.
      return .object(Dictionary(uniqueKeysWithValues: values.sorted(by: { $0.key < $1.key }).prefix(collectionLimit).map {
        ($0.key, bound($0.value))
      }))
    default: return self
    }
  }
}

/// How much of a tool call the transcript keeps, whether it came from a REST
/// window or the live stream, so a live call and its settled read match.
nonisolated enum OpenCodeToolBounds {
  static let textLimit = 20_000
  /// Total UTF-8 budget across all text chunks in `output: [String]`.
  static let totalOutputLimit = 20_000
  static let maxOutputChunks = 32
  static let collectionLimit = 100
  /// Maximum nested container levels inside tool `metadata`.
  static let metadataDepthLimit = 4
  /// Total byte budget across keys and strings in tool `metadata`.
  static let metadataByteLimit = 32_768
  private static let truncationMarker = "\n… output truncated"
  /// Small UI-read keys preserved whole (up to `textLimit`) outside the shared
  /// byte budget so large values such as `answers` or diffs can never starve them.
  private static let essentialIdentityKeys: Set<String> = [
    "shellID", "sessionID", "jobID", "title", "name", "exit", "status",
  ]

  static func output(_ texts: [String]) -> [String] {
    guard !texts.isEmpty else { return texts }
    if texts.count == 1 {
      let bounded = texts[0].bounded(to: textLimit)
      return bounded.utf8.count == texts[0].utf8.count ? texts : [bounded]
    }
    var remaining = totalOutputLimit
    var result: [String] = []
    result.reserveCapacity(min(texts.count, maxOutputChunks))
    var changed = false
    for (index, text) in texts.enumerated() {
      guard index < maxOutputChunks, remaining > 0 else {
        changed = true
        if result.last?.hasSuffix("… output truncated") != true {
          result.append("… output truncated")
        }
        break
      }
      let limit = min(textLimit, remaining)
      let bounded = text.bounded(to: limit)
      let wasTruncated = bounded.utf8.count != text.utf8.count
      if wasTruncated { changed = true }
      result.append(bounded)
      remaining = wasTruncated ? 0 : max(0, remaining - text.utf8.count)
    }
    return changed ? result : texts
  }

  static func metadata(_ metadata: [String: OpenCodeJSONValue]) -> [String: OpenCodeJSONValue] {
    guard !metadata.isEmpty else { return metadata }
    var checkBudget = metadataByteLimit
    var needsBound = metadata.count > collectionLimit
    if !needsBound {
      for (key, value) in metadata {
        checkBudget -= key.utf8.count
        if checkBudget < 0 || jsonNeedsBounding(value, depthRemaining: metadataDepthLimit, bytesRemaining: &checkBudget) {
          needsBound = true
          break
        }
      }
    }
    guard needsBound else { return metadata }
    // Deterministic ordering shared by REST and SSE: copy essential identity/scalar
    // keys whole first (outside the shared budget), then prioritize `answers`, then
    // remaining keys alphabetically within `metadataByteLimit`.
    func tier(of key: String) -> Int {
      if essentialIdentityKeys.contains(key) { return 0 }
      if key == "answers" { return 1 }
      return 2
    }
    let orderedKeys = metadata.keys.sorted { a, b in
      let ta = tier(of: a)
      let tb = tier(of: b)
      if ta != tb { return ta < tb }
      return a < b
    }
    var remaining = metadataByteLimit
    var bounded: [String: OpenCodeJSONValue] = [:]
    bounded.reserveCapacity(min(metadata.count, collectionLimit))
    for key in orderedKeys.prefix(collectionLimit) {
      guard let value = metadata[key] else { continue }
      if essentialIdentityKeys.contains(key) {
        switch value {
        case .null, .bool, .number:
          bounded[key] = value
        case let .string(text):
          bounded[key] = .string(text.bounded(to: textLimit))
        case .array, .object:
          var dedicatedBudget = textLimit
          bounded[key] = boundJSON(value, depthRemaining: metadataDepthLimit, bytesRemaining: &dedicatedBudget)
        }
        continue
      }
      guard remaining > 0 else { break }
      remaining = max(0, remaining - key.utf8.count)
      bounded[key] = boundJSON(value, depthRemaining: metadataDepthLimit, bytesRemaining: &remaining)
    }
    return bounded
  }

  private static func jsonNeedsBounding(
    _ value: OpenCodeJSONValue,
    depthRemaining: Int,
    bytesRemaining: inout Int
  ) -> Bool {
    switch value {
    case .null, .bool, .number:
      bytesRemaining -= 8
      return bytesRemaining < 0
    case let .string(text):
      bytesRemaining -= text.utf8.count
      if bytesRemaining < 0 { return true }
      guard text.utf8.count > textLimit,
            let end = text.index(text.startIndex, offsetBy: textLimit, limitedBy: text.endIndex)
      else { return false }
      return end < text.endIndex
    case let .array(values):
      if depthRemaining <= 0 || values.count > collectionLimit { return true }
      for item in values {
        if jsonNeedsBounding(item, depthRemaining: depthRemaining - 1, bytesRemaining: &bytesRemaining) {
          return true
        }
      }
      return false
    case let .object(values):
      if depthRemaining <= 0 || values.count > collectionLimit { return true }
      for (key, item) in values {
        bytesRemaining -= key.utf8.count
        if bytesRemaining < 0
            || jsonNeedsBounding(item, depthRemaining: depthRemaining - 1, bytesRemaining: &bytesRemaining) {
          return true
        }
      }
      return false
    }
  }

  private static func boundJSON(
    _ value: OpenCodeJSONValue,
    depthRemaining: Int,
    bytesRemaining: inout Int
  ) -> OpenCodeJSONValue {
    switch value {
    case .null, .bool, .number:
      bytesRemaining = max(0, bytesRemaining - 8)
      return value
    case let .string(text):
      let limit = min(textLimit, max(0, bytesRemaining))
      let cut = text.bounded(to: limit)
      let consumed = cut.hasSuffix(truncationMarker) ? limit : cut.utf8.count
      bytesRemaining = max(0, bytesRemaining - consumed)
      return .string(cut)
    case let .array(values):
      guard depthRemaining > 0 else { return .string("… output truncated") }
      var items: [OpenCodeJSONValue] = []
      items.reserveCapacity(min(values.count, collectionLimit))
      for item in values.prefix(collectionLimit) {
        guard bytesRemaining > 0 else { break }
        items.append(boundJSON(item, depthRemaining: depthRemaining - 1, bytesRemaining: &bytesRemaining))
      }
      return .array(items)
    case let .object(values):
      guard depthRemaining > 0 else { return .string("… output truncated") }
      var dict: [String: OpenCodeJSONValue] = [:]
      dict.reserveCapacity(min(values.count, collectionLimit))
      for key in values.keys.sorted().prefix(collectionLimit) {
        guard bytesRemaining > 0, let item = values[key] else { break }
        bytesRemaining = max(0, bytesRemaining - key.utf8.count)
        dict[key] = boundJSON(item, depthRemaining: depthRemaining - 1, bytesRemaining: &bytesRemaining)
      }
      return .object(dict)
    }
  }
}

private nonisolated final class ToolPayloadDigestBox: Sendable {
  struct Summary: Sendable {
    var digest: SHA256.Digest
    var isASCII: Bool
    var hasNaN: Bool
  }

  private let cached = Mutex<Summary?>(nil)

  func summary(
    input: OpenCodeJSONValue,
    output: [String],
    metadata: [String: OpenCodeJSONValue]
  ) -> Summary {
    if let hit = cached.withLock({ $0 }) { return hit }
    var hasher = SHA256()
    var isASCII = true
    var hasNaN = false

    func feedInt(_ value: Int) {
      var le = Int64(value).littleEndian
      withUnsafeBytes(of: &le) { hasher.update(bufferPointer: $0) }
    }

    func feedByte(_ byte: UInt8) {
      var b = byte
      withUnsafeBytes(of: &b) { hasher.update(bufferPointer: $0) }
    }

    func feedString(_ string: String) {
      let utf8 = string.utf8
      feedInt(utf8.count)
      let fed = utf8.withContiguousStorageIfAvailable { buf -> Bool in
        hasher.update(bufferPointer: UnsafeRawBufferPointer(buf))
        if isASCII {
          for byte in buf where byte >= 0x80 {
            isASCII = false
            break
          }
        }
        return true
      } ?? false
      if !fed {
        let bytes = Array(utf8)
        bytes.withUnsafeBytes { hasher.update(bufferPointer: $0) }
        if isASCII, bytes.contains(where: { $0 >= 0x80 }) { isASCII = false }
      }
    }

    func feedJSON(_ value: OpenCodeJSONValue) {
      switch value {
      case .null:
        feedByte(0)
      case let .bool(b):
        feedByte(b ? 1 : 2)
      case let .number(n):
        feedByte(3)
        if n.isNaN {
          hasNaN = true
        } else {
          let normalized = n == 0 ? 0.0 : n
          var bits = normalized.bitPattern.littleEndian
          withUnsafeBytes(of: &bits) { hasher.update(bufferPointer: $0) }
        }
      case let .string(s):
        feedByte(4)
        feedString(s)
      case let .array(arr):
        feedByte(5)
        feedInt(arr.count)
        for item in arr { feedJSON(item) }
      case let .object(dict):
        feedByte(6)
        feedInt(dict.count)
        for (k, v) in dict.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
          feedString(k)
          feedJSON(v)
        }
      }
    }

    feedJSON(input)
    feedInt(output.count)
    for chunk in output { feedString(chunk) }
    feedInt(metadata.count)
    for (k, v) in metadata.sorted(by: { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }) {
      feedString(k)
      feedJSON(v)
    }

    let result = Summary(digest: hasher.finalize(), isASCII: isASCII, hasNaN: hasNaN)
    cached.withLock { $0 = result }
    return result
  }
}

nonisolated struct OpenCodeToolCall: Equatable, Codable, Sendable {
  enum Status: String, Equatable, Codable, Sendable { case streaming, running, completed, error }

  var callID: String
  var messageID: String? = nil
  var name: String
  var status: Status
  var input: OpenCodeJSONValue {
    didSet { payloadDigest = ToolPayloadDigestBox() }
  }
  var output: [String] {
    didSet { payloadDigest = ToolPayloadDigestBox() }
  }
  var error: String?
  /// The error's `type`, such as `permission.rejected`.
  var errorType: String? = nil
  var metadata: [String: OpenCodeJSONValue] {
    didSet { payloadDigest = ToolPayloadDigestBox() }
  }
  /// Optional for snapshots saved before tool images were supported.
  var images: [OpenCodeImageAttachment]? = nil
  var movies: [OpenCodeTranscriptFile]? = nil
  /// When the tool began running (`time.ran`, else `time.created`). Live
  /// events don't carry it; REST windows do.
  var startedAt: Date? = nil
  /// When it settled (`time.completed`), from REST windows only.
  var completedAt: Date? = nil
  private var payloadDigest = ToolPayloadDigestBox()

  init(
    callID: String,
    messageID: String? = nil,
    name: String,
    status: Status,
    input: OpenCodeJSONValue,
    output: [String],
    error: String?,
    errorType: String? = nil,
    metadata: [String: OpenCodeJSONValue],
    images: [OpenCodeImageAttachment]? = nil,
    movies: [OpenCodeTranscriptFile]? = nil,
    startedAt: Date? = nil,
    completedAt: Date? = nil
  ) {
    self.callID = callID
    self.messageID = messageID
    self.name = name
    self.status = status
    self.input = input
    self.output = output
    self.error = error
    self.errorType = errorType
    self.metadata = metadata
    self.images = images
    self.movies = movies
    self.startedAt = startedAt
    self.completedAt = completedAt
  }

  private enum CodingKeys: String, CodingKey {
    case callID, messageID, name, status, input, output, error, errorType, metadata, images, movies, startedAt, completedAt
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.callID == rhs.callID,
          lhs.status == rhs.status,
          lhs.name == rhs.name,
          lhs.messageID == rhs.messageID,
          lhs.startedAt == rhs.startedAt,
          lhs.completedAt == rhs.completedAt,
          lhs.errorType == rhs.errorType,
          lhs.error == rhs.error,
          lhs.output.count == rhs.output.count,
          lhs.metadata.count == rhs.metadata.count,
          lhs.images?.count == rhs.images?.count,
          lhs.movies?.count == rhs.movies?.count
    else { return false }
    guard lhs.images == rhs.images, lhs.movies == rhs.movies else { return false }
    if lhs.payloadDigest === rhs.payloadDigest { return true }
    let a = lhs.payloadDigest.summary(input: lhs.input, output: lhs.output, metadata: lhs.metadata)
    let b = rhs.payloadDigest.summary(input: rhs.input, output: rhs.output, metadata: rhs.metadata)
    if a.hasNaN || b.hasNaN {
      return lhs.input == rhs.input && lhs.output == rhs.output && lhs.metadata == rhs.metadata
    }
    if a.digest == b.digest { return true }
    if a.isASCII && b.isASCII { return false }
    return lhs.input == rhs.input && lhs.output == rhs.output && lhs.metadata == rhs.metadata
  }

  var imageAttachments: [OpenCodeImageAttachment] { images ?? [] }

  var isShell: Bool { name == "shell" || name == "bash" }

  /// The row title shared with the Used N summary, as the desktop app names
  /// tools: "Shell", "Read", "Web fetch". OpenCode's own plugin tools drop
  /// their product prefix: `opencode_image_edit` is "Image edit".
  var displayName: String { Self.displayName(for: name) }

  static func displayName(for name: String) -> String {
    if name == "bash" { return "Shell" }
    let bare = name.hasPrefix("opencode_") && name.count > 9 ? String(name.dropFirst(9)) : name
    let words = bare.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
    return words.prefix(1).uppercased() + words.dropFirst()
  }

  private func inputString(_ key: String) -> String? {
    input.object?[key]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
  }

  private var inputPath: String? {
    ["path", "filePath", "file_path"].lazy.compactMap(inputString).first
  }

  /// The file a read, write, or edit touched, when its name is one the
  /// viewer can open (folders and globs are not).
  var fileReference: AgentFileReference? {
    guard !isShell, let path = inputPath, !path.contains("*"),
          let file = AgentFileReference.withLocation(path), file.hasViewableName
    else { return nil }
    return file
  }

  /// The row's one-line detail: the command, file name, pattern, URL, or query.
  var subtitle: String? {
    if isShell { return inputString("command")?.firstLine }
    if name == "execute", let code = inputString("code") {
      let tools = Self.calledTools(in: code)
      return tools.isEmpty ? code.firstLine : tools.joined(separator: ", ")
    }
    if let path = inputPath {
      return (path as NSString).lastPathComponent
    }
    return ["pattern", "url", "query", "description", "name"].lazy.compactMap(inputString).first?.firstLine
  }

  /// The tools a Code Mode script calls, in order: `slack.search` for
  /// `tools.slack.search(` or `tools["slack"].search(`.
  static func calledTools(in code: String) -> [String] {
    let pattern = /\btools(?:\.([A-Za-z_][\w]*)|\[\s*["']([^"']+)["']\s*\])(?:\.([A-Za-z_][\w]*)|\[\s*["']([^"']+)["']\s*\])?\s*\(/
    var seen: [String] = []
    for match in code.matches(of: pattern) {
      guard let namespace = match.output.1 ?? match.output.2 else { continue }
      let name = [String(namespace), (match.output.3 ?? match.output.4).map(String.init)].compactMap { $0 }.joined(separator: ".")
      if !seen.contains(name) { seen.append(name) }
    }
    return seen
  }

  /// Readable arguments for the expanded row: scalars as text, anything
  /// structured as compact JSON. The shell command has its own block.
  var arguments: [(key: String, value: String)] {
    guard let values = input.object else {
      if case let .string(raw) = input, !raw.isEmpty { return [("input", raw)] }
      return []
    }
    return values.keys.sorted().compactMap { key in
      if isShell && (key == "command" || key == "description") { return nil }
      guard let value = values[key] else { return nil }
      switch value {
      case .null: return nil
      case let .string(text): return (key, text)
      case let .bool(flag): return (key, flag ? "true" : "false")
      case let .number(number): return (key, number.formatted(.number.grouping(.never)))
      case .array, .object: return (key, value.compactText)
      }
    }
  }
}

nonisolated extension OpenCodeToolCall.Status {
  static func tool(_ value: String?) -> Self { value.flatMap(Self.init(rawValue:)) ?? .completed }

  static func shell(_ value: String?, exit: Int?) -> Self {
    switch value {
    case "running": .running
    case "exited" where exit == nil || exit == 0: .completed
    default: .error
    }
  }
}

nonisolated struct OpenCodeQuestion: Equatable, Sendable {
  var question: String
  var header: String
}

nonisolated extension OpenCodeToolCall {
  /// The question tool remains in transcript history after it is answered.
  var questions: [OpenCodeQuestion]? {
    guard name == "question",
          case let .array(values)? = input.object?["questions"] else { return nil }
    let questions = values.compactMap(OpenCodeQuestion.init(toolInput:))
    return questions.isEmpty ? nil : questions
  }

  /// The question tool's answers, one list per question (`metadata.answers`).
  var questionAnswers: [[String]] {
    guard case let .array(values)? = metadata["answers"] else { return [] }
    return values.map { value in
      guard case let .array(items) = value else { return [] }
      return items.compactMap(\.string)
    }
  }

  /// The person said no: a denied permission or a dismissed question. These
  /// read as answers, not failures.
  enum Decline: Equatable, Sendable { case denied, dismissed }

  static let declinedMessage = "The user declined this tool call"

  var decline: Decline? {
    guard status == .error else { return nil }
    if name == "question" { return .dismissed }
    if errorType == "permission.rejected" || error == Self.declinedMessage { return .denied }
    return nil
  }

  /// What the person said when they denied or dismissed with a reason.
  var declineReason: String? {
    guard decline != nil, let error = error?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty,
          error != Self.declinedMessage, error != "The user dismissed this question" else { return nil }
    return error
  }
}

nonisolated private extension OpenCodeQuestion {
  init?(toolInput: OpenCodeJSONValue) {
    guard let value = toolInput.object,
          let question = value["question"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
          !question.isEmpty else { return nil }
    self.question = question
    header = value["header"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }
}

nonisolated private extension JSONEncoder {
  static var pretty: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return encoder
  }
}

nonisolated extension String {
  var nonEmpty: String? { isEmpty ? nil : self }
  var firstLine: String { split(whereSeparator: \.isNewline).first.map(String.init) ?? self }

  func bounded(to limit: Int) -> String {
    // UTF-8 length is O(1) for native strings and never below the character count.
    guard utf8.count > limit,
          let end = index(startIndex, offsetBy: limit, limitedBy: endIndex),
          end < endIndex
    else { return self }
    return String(self[..<end]) + "\n… output truncated"
  }
}
