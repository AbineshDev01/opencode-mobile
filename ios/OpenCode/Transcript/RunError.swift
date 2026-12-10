import Foundation

/// A run that ended early: an assistant message's `error`, or an `idle`
/// message's when the run failed before any reply (V2 `Session.StructuredError`).
/// The transcript shows it in the Working line's place, in plain words, with
/// one way forward; the type and the provider's message stay for Details.
nonisolated struct OpenCodeRunError: Equatable, Codable, Sendable {
  static let maxRetryAfterMs = 45 * 86_400_000

  var type: String
  var message: String
  var status: Int? = nil
  /// Recorded on the run's `idle` message: nothing replied before it failed.
  var beforeReply = false
  var retryAfterMs: Int? = nil
  var resetAt: Date? = nil

  /// What to do about it, by what went wrong.
  enum Action: String, Equatable, Codable, Sendable, CaseIterable {
    /// Sends “Continue”, so the agent picks up where the run stopped.
    case tryAgain
    /// Undoes the last message (V2's revert) and puts its words back in the composer.
    case edit
    case compact
    case switchModel

    var title: String {
      switch self {
      case .tryAgain: "Try Again"
      case .edit: "Edit"
      case .compact: "Compact"
      case .switchModel: "Switch Model"
      }
    }

    var symbol: String {
      switch self {
      case .tryAgain: "arrow.clockwise"
      case .edit: "pencil"
      case .compact: "rectangle.compress.vertical"
      case .switchModel: "cpu"
      }
    }
  }

  /// A stop the reader asked for (Stop, or a denied request) is no failure.
  var isStop: Bool { type == "aborted" || type == "permission.rejected" }

  /// The line the transcript shows.
  var line: String {
    switch type {
    case "aborted": "Interrupted"
    case "permission.rejected": "Interrupted after a denied request"
    case "provider.content-filter": "Safety filter blocked the reply"
    case "provider.rate-limit": "Rate limit reached"
    case "provider.quota": "Usage limit reached"
    case "provider.free-limit": "Free usage limit reached"
    case "provider.go-limit": "OpenCode Go usage limit reached"
    case "provider.budget-limit": "Workspace usage limit reached"
    case "provider.model-budget-limit": "Model spend limit reached"
    case "provider.chatgpt-limit", "provider.chatgpt-workspace-limit": "ChatGPT usage limit reached"
    case "provider.auth": "The provider rejected its key"
    case "provider.invalid-request": isContextOverflow ? "Session too long for this model" : "The provider rejected the request"
    case "provider.internal": isOverloaded ? "The model is overloaded" : "The provider had a problem"
    case "provider.transport": "Connection to the model dropped"
    case "provider.timeout": "The model took too long to reply"
    case "provider.invalid-output": "The model’s reply couldn’t be read"
    case "provider.no-route", "provider.unknown": "This model isn’t available"
    case "provider.unsupported-operation": "This model can’t do that"
    case "tool.execution": "A tool failed and the run stopped"
    default: cleanedSummary ?? "The run stopped with an error"
    }
  }

  /// Shown in `RunErrorRow`: includes remaining reset time while a quota/limit window is active.
  func displayLine(at now: Date = .now) -> String {
    guard !isStop, let remaining = remainingResetText(at: now) else { return line }
    return "\(line) · resets in \(remaining)"
  }

  /// Human-readable countdown while `resetAt` is still in the future.
  func remainingResetText(at now: Date = .now) -> String? {
    guard let resetAt else { return nil }
    let delta = resetAt.timeIntervalSince(now)
    guard delta > 0, delta <= Double(Self.maxRetryAfterMs) / 1_000 else { return nil }
    let remainingSeconds = Int(delta.rounded(.up))
    if remainingSeconds < 60 { return "\(remainingSeconds)s" }
    let totalMinutes = Int((Double(remainingSeconds) / 60).rounded(.up))
    if totalMinutes < 60 { return "\(totalMinutes)m" }
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    if hours < 24 {
      return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
    }
    let days = hours / 24
    let remHours = hours % 24
    return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
  }

  /// Unwraps JSON error envelopes and extracts a clean plain-English summary
  /// for unmapped error types instead of hiding the message (#185).
  var cleanedSummary: String? {
    guard !isStop else { return nil }
    var candidate = Self.unwrapErrorMessage(message)
    if candidate.lowercased().hasPrefix("error:") {
      candidate = String(candidate.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let firstLine = candidate
      .components(separatedBy: .newlines)
      .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
      .first(where: { !$0.isEmpty })
    else { return nil }
    // Never surface raw JSON objects/arrays or bare error identifiers.
    if firstLine.hasPrefix("{") || firstLine.hasPrefix("[") { return nil }
    if !firstLine.contains(" "), (firstLine.contains(".") || firstLine.contains("_")) { return nil }
    var summary = firstLine
    while summary.last == "." { summary.removeLast() }
    guard !summary.isEmpty else { return nil }
    if summary.count > 120 {
      summary = String(summary.prefix(119)).trimmingCharacters(in: .whitespaces) + "…"
    }
    return summary
  }

  private static func unwrapErrorMessage(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.lowercased().hasPrefix("error:") {
      text = String(text.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    for _ in 0..<2 {
      guard text.hasPrefix("{"), let data = text.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      else { break }
      if let errObj = obj["error"] as? [String: Any], let msg = errObj["message"] as? String, !msg.isEmpty {
        text = msg.trimmingCharacters(in: .whitespacesAndNewlines)
      } else if let msg = obj["message"] as? String, !msg.isEmpty {
        text = msg.trimmingCharacters(in: .whitespacesAndNewlines)
      } else {
        break
      }
    }
    if let brace = text.range(of: " {") {
      let tail = String(text[brace.lowerBound...]).trimmingCharacters(in: .whitespaces)
      if tail.hasSuffix("}"), let data = tail.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
        let prefix = String(text[..<brace.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty { text = prefix }
      }
    }
    return text
  }

  /// The one action the line offers; the hold menu has the rest.
  var action: Action? {
    switch type {
    case "aborted", "permission.rejected": nil
    case "provider.content-filter": .edit
    case "provider.invalid-request": isContextOverflow ? .compact : .edit
    case "provider.quota", "provider.free-limit", "provider.go-limit",
         "provider.budget-limit", "provider.model-budget-limit",
         "provider.chatgpt-limit", "provider.chatgpt-workspace-limit",
         "provider.auth", "provider.no-route", "provider.unknown",
         "provider.unsupported-operation":
      .switchModel
    default: .tryAgain
    }
  }

  /// Every action that could help, the line's own first.
  var actions: [Action] {
    guard !isStop else { return [] }
    var all: [Action] = action.map { [$0] } ?? []
    for other in [Action.tryAgain, .edit, .switchModel] where !all.contains(other) { all.append(other) }
    if isContextOverflow, !all.contains(.compact) { all.append(.compact) }
    return all
  }

  /// The raw type and the provider's message, for Details and Copy.
  var details: String {
    let code = status.map { "\(type) · \($0)" } ?? type
    return message.isEmpty ? code : "\(code)\n\(message)"
  }

  /// V2 classifies an overflowing prompt as an invalid request; its message
  /// carries the provider's wording (`isContextOverflow` in `packages/ai`).
  var isContextOverflow: Bool {
    let text = message.lowercased()
    return ["prompt is too long", "context length", "context_length_exceeded", "context window", "maximum context",
            "too many tokens", "input is too long", "exceeds the context"].contains { text.contains($0) }
  }

  private var isOverloaded: Bool {
    status == 529 || message.lowercased().contains("overloaded")
  }
}

/// The server's automatic retry after a failed step (`Assistant.retry`): the
/// Working line counts down to the next attempt.
nonisolated struct OpenCodeRunRetry: Equatable, Codable, Sendable {
  var attempt: Int
  var at: Date
  var error: OpenCodeRunError

  /// “Rate limit reached · retrying in 4 s”, then “… · retrying”.
  func title(at now: Date) -> String {
    let seconds = Int(at.timeIntervalSince(now).rounded(.up))
    return seconds > 0 ? "\(error.line) · retrying in \(seconds) s" : "\(error.line) · retrying"
  }
}
