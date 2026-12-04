import Foundation
import SwiftUI
import Testing
@testable import OpenCode

/// Differential parity tests comparing Swift implementations against the optional
/// Rust `opencode_core` XCFramework (`anomalyco/client-core-rs`) when linked
/// via `USE_CLIENT_CORE_RS=1`.
///
/// When `OpenCodeCore` is not linked (default builds), `OpenCodeCoreBridge.isAvailable`
/// is `false` and each test exits cleanly so non-Rust builds stay green.
@MainActor
struct ClientCoreParityTests {
  // MARK: - Pairing Links

  @Test func pairingLinkParity() {
    guard OpenCodeCoreBridge.isAvailable else { return }

    let pairPayload = "eyJjb2RlIjoiQWIzX3gtOVEiLCJ1cmxzIjpbImh0dHBzOi8vYm94LmV4YW1wbGUiLCJodHRwOi8vMTkyLjE2OC4xLjEwOjQwOTYiXSwibmFtZSI6IiBBbm9tYWx5IEJveCAifQ"

    // Accepted cases: all 4 routes, path-segment codes, /pair/, literal '+' vs %20
    let accepted: [(name: String, input: String, code: String, urls: [String], linkName: String?)] = [
      (
        "json_basic",
        #"{"code":"abc","urls":["https://box.example"]}"#,
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "pair_page_trailing_slash",
        "https://opencode.ai/pair/#\(pairPayload)",
        "Ab3_x-9Q",
        ["https://box.example", "http://192.168.1.10:4096"],
        "Anomaly Box"
      ),
      (
        "deeplink_opencode_pair",
        "opencode://pair?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_connect",
        "opencode://connect?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_ios_pair",
        "opencode-ios://pair?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_ios_connect",
        "opencode-ios://connect?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_code_pair",
        "opencode-ios://pair/abc?url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_code_connect",
        "opencode://connect/abc?url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_and_matching_query_code",
        "opencode-ios://pair/abc?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_literal_plus_preserved",
        "opencode-ios://pair?code=abc&url=https://box.example&name=Anomaly+Box",
        "abc",
        ["https://box.example"],
        "Anomaly+Box"
      ),
      (
        "deeplink_percent20_space",
        "opencode-ios://pair?code=abc&url=https://box.example&name=Anomaly%20Box",
        "abc",
        ["https://box.example"],
        "Anomaly Box"
      ),
    ]

    for c in accepted {
      let rust = OpenCodeCoreBridge.parsePairingLink(c.input)
      let swift = OpenCodePairingLink.decode(c.input)
      #expect(rust != nil, "Rust should accept \(c.name)")
      #expect(swift != nil, "Swift should accept \(c.name)")
      if let rust, let swift {
        #expect(rust.code == c.code, "\(c.name) rust code")
        #expect(rust.urls == c.urls, "\(c.name) rust urls")
        #expect(rust.name == c.linkName, "\(c.name) rust name")
        #expect(swift.code == rust.code, "\(c.name) swift/rust code parity")
        #expect(swift.candidateOrigins == rust.urls, "\(c.name) swift/rust urls parity")
        #expect(swift.name == rust.name, "\(c.name) swift/rust name parity")
      }
    }

    // Rejected cases: strict query allowlist, empty segments, fragments, bad slashes, schemeless URLs, whitespace code
    let rejected: [(name: String, input: String)] = [
      ("deeplink_unknown_param_label", "opencode-ios://pair?code=abc&url=https://box.example&name=A&label=B"),
      ("deeplink_password_param", "opencode://pair?code=abc&url=https://box.example&password=pw"),
      ("deeplink_token_param", "opencode://pair?code=abc&url=https://box.example&token=tok"),
      ("deeplink_empty_segment_double_amp", "opencode-ios://pair?code=abc&&url=https://box.example"),
      ("deeplink_leading_amp", "opencode://pair?&code=abc&url=https://box.example"),
      ("deeplink_trailing_amp", "opencode://pair?code=abc&url=https://box.example&"),
      ("deeplink_empty_fragment", "opencode-ios://pair?code=abc&url=https://box.example#"),
      ("deeplink_mismatched_path_query_code", "opencode-ios://pair/abc?code=xyz&url=https://box.example"),
      ("deeplink_empty_urls_array", "opencode://pair?code=abc&url=https://box.example&urls=%5B%5D"),
      ("pair_page_double_slash", "https://opencode.ai/pair//#\(pairPayload)"),
      ("direct_trailing_slash", "https://box.example/auth/connect/abc/"),
      ("json_double_trailing_slash", #"{"code":"abc","urls":["https://box.example//"]}"#),
      ("json_code_with_spaces", #"{"code":" abc ","urls":["https://box.example"]}"#),
      ("json_url_missing_scheme", #"{"code":"abc","urls":["box.example:4096"]}"#),
    ]

    for c in rejected {
      #expect(OpenCodeCoreBridge.parsePairingLink(c.input) == nil, "Rust should reject \(c.name)")
      #expect(OpenCodePairingLink.decode(c.input) == nil, "Swift should reject \(c.name)")
    }
  }

  // MARK: - ATS / allowsInsecureHTTP & Route Classification

  @Test func allowsInsecureHTTPAndRouteParity() {
    guard OpenCodeCoreBridge.isAvailable else { return }

    let allowedHTTP = [
      "https://opencode.ai",
      "http://localhost:4096",
      "http://127.0.0.1:4096",
      "http://100.64.1.2:4096",
      "http://192.168.1.5:4096",
      "http://mybox:4096",
      "http://mybox.:4096",
      "http://mac.tail1234.ts.net:4096",
      "http://mac.local:4096",
      "http://box.netbird.cloud:4096",
      "http://box.netbird.selfhosted:4096",
      "http://ts.net",
      "http://home.arpa",
      "http://internal",
      "http://netbird.cloud",
      "http://netbird.selfhosted",
    ]
    for url in allowedHTTP {
      #expect(OpenCodeCoreBridge.allowsInsecureHttp(url) == true, "Expected allowsInsecureHttp=true for \(url)")
    }

    let disallowedHTTP = [
      "http://foo.netbird.evil.com",
      "http://foo.netbird.evil.com:4096",
      "http://opencode.ai",
      "http://8.8.8.8:4096",
      "http://[2001:db8::1]:4096",
    ]
    for url in disallowedHTTP {
      #expect(OpenCodeCoreBridge.allowsInsecureHttp(url) == false, "Expected allowsInsecureHttp=false for \(url)")
    }

    // Spoofed netbird domain must classify as internet, not localNetwork
    #expect(OpenCodeCoreBridge.classifyRoute("http://foo.netbird.evil.com:4096") == .internet)
    #expect(ConnectionRoute(url: "http://foo.netbird.evil.com:4096") == .internet)
    #expect(OpenCodeCoreBridge.classifyRoute("http://box.netbird.cloud:4096") == .localNetwork)
    #expect(OpenCodeCoreBridge.classifyRoute("http://box.netbird.selfhosted:4096") == .localNetwork)

    // Empty username in serverPersistenceID preserves leading pipe matching OpenCodeServer.persistenceID
    let emptyUserServer = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
    let rustEmptyPid = OpenCodeCoreBridge.serverPersistenceID(
      profileJson: #"{"url":"http://localhost:4096","username":""}"#
    )
    #expect(rustEmptyPid == emptyUserServer.persistenceID)
    #expect(rustEmptyPid == "|http://localhost:4096")
  }

  // MARK: - NetworkRetry

  private struct RetryDecisionPayload: Decodable, Equatable {
    let kind: String
    let delay_ms: UInt64?
    let wait_for_network: Bool?
  }

  private func evalRetry(_ json: String) -> RetryDecisionPayload? {
    guard let out = OpenCodeCoreBridge.evaluateRetry(requestJson: json),
          let data = out.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(RetryDecisionPayload.self, from: data)
  }

  @Test func networkRetryParity() {
    guard OpenCodeCoreBridge.isAvailable else { return }

    // DELETE and TRACE are unsafe (matching Rust RequestIdempotency::for_http_method)
    #expect(RequestIdempotency(method: "GET") == .idempotent)
    #expect(RequestIdempotency(method: "HEAD") == .idempotent)
    #expect(RequestIdempotency(method: "PUT") == .idempotent)
    #expect(RequestIdempotency(method: "OPTIONS") == .idempotent)
    #expect(RequestIdempotency(method: "DELETE") == .unsafe)
    #expect(RequestIdempotency(method: "TRACE") == .unsafe)
    #expect(RequestIdempotency(method: "POST") == .unsafe)
    #expect(RequestIdempotency(method: "PATCH") == .unsafe)

    // Unsafe method (e.g. DELETE/TRACE) gives up on interrupted transport, retries on not_sent
    let unsafeInterrupted = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":0,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(unsafeInterrupted?.kind == "give_up")

    let unsafeNotSent = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":0,"outcome":{"kind":"transport","failure":"not_sent"},"jitter_unit":1.0}
    """#)
    #expect(unsafeNotSent?.kind == "retry")
    #expect(unsafeNotSent?.delay_ms == 1_000)

    // Retry window includes planned backoff delay (28_000 + 4_000 > 30_000 => give_up)
    let delayExceedsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":3,"elapsed_ms":28000,"outcome":{"kind":"transport","failure":"timed_out"},"jitter_unit":1.0}
    """#)
    #expect(delayExceedsWindow?.kind == "give_up")

    // Retry-After exceeding remaining retry window (26_000 + 5_000 > 30_000 => give_up)
    let retryAfterExceedsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":26000,"outcome":{"kind":"http_status","status":429,"retry_after_ms":5000},"jitter_unit":0.5}
    """#)
    #expect(retryAfterExceedsWindow?.kind == "give_up")

    // Fits exactly within 30_000ms window (29_000 + 1_000 <= 30_000 => retry)
    let fitsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":1,"elapsed_ms":29000,"outcome":{"kind":"transport","failure":"timed_out"},"jitter_unit":1.0}
    """#)
    #expect(fitsWindow?.kind == "retry")
    #expect(fitsWindow?.delay_ms == 1_000)

    // Stream fast window is inclusive at exact 15_000ms boundary (capped at 2_000ms)
    let streamAt15s = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":5,"elapsed_ms":15000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamAt15s?.kind == "retry")
    #expect(streamAt15s?.delay_ms == 2_000)

    // Strictly after 15s with slow_attempt=1 => 2_000 * 2^1 = 4_000ms (matching iOS EventStreamReconnect)
    let streamSlow1 = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":6,"slow_attempt":1,"elapsed_ms":16000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlow1?.kind == "retry")
    #expect(streamSlow1?.delay_ms == 4_000)

    // slow_attempt=2 after fast window => 2_000 * 2^2 = 8_000ms
    let streamSlow2 = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":11,"slow_attempt":2,"elapsed_ms":20000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlow2?.kind == "retry")
    #expect(streamSlow2?.delay_ms == 8_000)

    // Inside inclusive fast window, slow_attempt stays capped at 2_000ms
    let streamSlowInsideFast = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":10,"slow_attempt":3,"elapsed_ms":15000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlowInsideFast?.kind == "retry")
    #expect(streamSlowInsideFast?.delay_ms == 2_000)

    // Offline short-circuit waits for network with delay_ms=0 while within window
    let offlineRetry = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":2,"elapsed_ms":29500,"offline":true,"outcome":{"kind":"transport","failure":"not_sent"},"jitter_unit":1.0}
    """#)
    #expect(offlineRetry?.kind == "retry")
    #expect(offlineRetry?.delay_ms == 0)
    #expect(offlineRetry?.wait_for_network == true)
  }

  // MARK: - MarkdownTailHeal (all 7 fixed cases)

  @Test func markdownTailHealParity() {
    guard OpenCodeCoreBridge.isAvailable else { return }

    let cases: [(name: String, input: String, expected: String)] = [
      ("reopened_italic_star", "*foo*bar*baz", "*foo*bar*baz*"),
      ("unclosed_single_star_italic", "hello *world", "hello *world*"),
      ("latex_paren_then_star", #"\(w^{*}\) and *next"#, #"\(w^{*}\) and *next*"#),
      ("dangling_bold_after_space", "Paragraph **", "Paragraph"),
      ("unclosed_bold_italic_triple_star", "***both", "***both***"),
      ("trailing_space_before_close", "hello **world ", "hello **world**"),
      ("double_underscore", "hello __bold", "hello __bold__"),
      ("basic_bold", "hello **bold", "hello **bold**"),
      ("unfinished_link", "see [docs](https://example", "see docs"),
      ("unfinished_image", "see ![img](https://example", "see "),
      ("utf8_bold", "Café **naïve", "Café **naïve**"),
      ("closed_bold_heading", "**Bold heading:** details", "**Bold heading:** details"),
    ]

    for c in cases {
      let swift = MarkdownTailHeal.heal(c.input)
      let rust = OpenCodeCoreBridge.healMarkdownTail(c.input)
      #expect(swift == c.expected, "\(c.name) swift")
      #expect(rust == c.expected, "\(c.name) rust")
      #expect(rust == swift, "\(c.name) swift/rust parity")
    }
  }

  // MARK: - Markdown Blocks: U+1FEF fence, \[...\] display math, [~] active task items

  @Test func markdownBlockParseParity() throws {
    guard OpenCodeCoreBridge.isAvailable else { return }

    // 1. U+1FEF (GREEK VARIA) fence
    let variaDoc = "Intro\n\u{1FEF}\u{1FEF}\u{1FEF}swift\nlet x = 1\n\u{1FEF}\u{1FEF}\u{1FEF}\nOutro"
    let swiftVaria = OpenCodeMarkdownBlock.blocks(from: variaDoc, inlineCache: nil)
    #expect(swiftVaria.count == 3)
    if case let .code(code) = swiftVaria[1].kind {
      #expect(code.language == "swift")
      #expect(code.source == "let x = 1")
    } else {
      Issue.record("Expected Swift code block for U+1FEF fence")
    }

    let rustVariaJson = try #require(OpenCodeCoreBridge.parseMarkdown(variaDoc))
    let rustVariaArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustVariaJson.utf8)) as? [[String: Any]]
    )
    #expect(rustVariaArr.count == 3)
    let rustCodeBlock = try #require(rustVariaArr[1]["CodeBlock"] as? [String: Any])
    #expect(rustCodeBlock["language"] as? String == "swift")
    #expect(rustCodeBlock["code"] as? String == "let x = 1")
    #expect(rustCodeBlock["closed"] as? Bool == true)

    // 2. \[...\] display math (multi-line and single-line)
    let bracketMathDoc = "\\[\nx^2 + y^2 = z^2\n\\]"
    let swiftMath = OpenCodeMarkdownBlock.blocks(from: bracketMathDoc, inlineCache: nil)
    #expect(swiftMath.count == 1)
    if case let .math(math) = swiftMath[0].kind {
      #expect(math.source == "x^2 + y^2 = z^2")
    } else {
      Issue.record("Expected Swift math block for \\[...\\]")
    }

    let rustMathJson = try #require(OpenCodeCoreBridge.parseMarkdown(bracketMathDoc))
    let rustMathArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustMathJson.utf8)) as? [[String: Any]]
    )
    #expect(rustMathArr.count == 1)
    let rustMathBlock = try #require(rustMathArr[0]["MathBlock"] as? [String: Any])
    #expect(rustMathBlock["tex"] as? String == "x^2 + y^2 = z^2")
    #expect(rustMathBlock["closed"] as? Bool == true)

    let singleLineMath = "\\[ E = mc^2 \\]"
    let rustSingleMathJson = try #require(OpenCodeCoreBridge.parseMarkdown(singleLineMath))
    let rustSingleMathArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustSingleMathJson.utf8)) as? [[String: Any]]
    )
    let rustSingleMathBlock = try #require(rustSingleMathArr.first?["MathBlock"] as? [String: Any])
    #expect(rustSingleMathBlock["tex"] as? String == "E = mc^2")

    // 3. [~] active task items alongside [ ] open and [x] done
    let taskDoc = "- [ ] open\n- [~] active\n- [x] done"
    let swiftTasks = OpenCodeMarkdownBlock.blocks(from: taskDoc, inlineCache: nil)
    #expect(swiftTasks.count == 3)
    let swiftMarkers = swiftTasks.compactMap { block -> String? in
      if case let .listItem(marker, _, _) = block.kind { return marker }
      return nil
    }
    #expect(swiftMarkers == ["[ ]", "[~]", "[x]"])

    let rustTasksJson = try #require(OpenCodeCoreBridge.parseMarkdown(taskDoc))
    let rustTasksArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustTasksJson.utf8)) as? [[String: Any]]
    )
    #expect(rustTasksArr.count == 1)
    let rustList = try #require(rustTasksArr[0]["List"] as? [String: Any])
    #expect(rustList["ordered"] as? Bool == false)
    let rustItems = try #require(rustList["items"] as? [[String: Any]])
    #expect(rustItems.count == 3)
    // Open: checked=false, active omitted
    #expect(rustItems[0]["checked"] as? Bool == false)
    #expect(rustItems[0]["active"] == nil)
    // Active: checked=false, active=true
    #expect(rustItems[1]["checked"] as? Bool == false)
    #expect(rustItems[1]["active"] as? Bool == true)
    // Done: checked=true, active omitted
    #expect(rustItems[2]["checked"] as? Bool == true)
    #expect(rustItems[2]["active"] == nil)
  }

  // MARK: - SyntaxHighlighter: shell echo + generic # comments

  private struct RustHighlightToken: Decodable {
    let start: Int
    let end: Int
    let kind: String
  }

  private struct RustHighlightResult: Decodable {
    let tokens: [RustHighlightToken]
  }

  private func rustTokens(code: String, language: String?) throws -> [(String, String)] {
    let json = try #require(OpenCodeCoreBridge.highlightCode(code, language: language))
    let decoded = try JSONDecoder().decode(RustHighlightResult.self, from: Data(json.utf8))
    let bytes = Array(code.utf8)
    return decoded.tokens.map { tok in
      let slice = String(decoding: bytes[tok.start..<tok.end], as: UTF8.self)
      return (slice, tok.kind)
    }
  }

  private func swiftTokens(code: String, language: String?) -> [(String, String)] {
    let attr = SyntaxHighlighter.highlight(code, language: language)
    var out: [(String, String)] = []
    for run in attr.runs {
      guard let color = run.foregroundColor else { continue }
      let kind: String
      if color == ThemePalette.syntaxKeyword { kind = "Keyword" }
      else if color == ThemePalette.syntaxString { kind = "String" }
      else if color == ThemePalette.syntaxNumber { kind = "Number" }
      else if color == ThemePalette.syntaxComment { kind = "Comment" }
      else if color == ThemePalette.syntaxType { kind = "Type" }
      else { continue }
      out.append((String(attr[run.range].characters), kind))
    }
    return out
  }

  @Test func syntaxHighlighterParity() throws {
    guard OpenCodeCoreBridge.isAvailable else { return }

    // 1. Shell `echo` keyword across bash/sh/zsh/shell
    let shellCode = "if [ -n \"$x\" ]; then\n  echo 'hi' # note\nfi"
    for lang in ["bash", "sh", "zsh", "shell"] {
      let rust = try rustTokens(code: shellCode, language: lang)
      let swift = swiftTokens(code: shellCode, language: lang)
      #expect(rust.contains(where: { $0 == ("echo", "Keyword") }), "Rust \(lang) should highlight echo as Keyword")
      #expect(swift.contains(where: { $0 == ("echo", "Keyword") }), "Swift \(lang) should highlight echo as Keyword")
      #expect(rust.map { "\($0.1):\($0.0)" } == swift.map { "\($0.1):\($0.0)" }, "\(lang) full token parity")
    }

    // 2. Generic / nil language supports `#` hash line comments
    let genericCode = "func test() { return 'hi' # note\n}"
    for lang in [nil, "unknown-lang"] as [String?] {
      let rust = try rustTokens(code: genericCode, language: lang)
      let swift = swiftTokens(code: genericCode, language: lang)
      #expect(rust.contains(where: { $0 == ("# note", "Comment") }), "Rust generic should highlight # comment")
      #expect(swift.contains(where: { $0 == ("# note", "Comment") }), "Swift generic should highlight # comment")
      #expect(rust.map { "\($0.1):\($0.0)" } == swift.map { "\($0.1):\($0.0)" }, "generic(\(lang ?? "nil")) full token parity")
    }
  }

  // MARK: - ModelSearch: version hyphen-dot, snt/gmn fuzzy, no mid-number digit, tie order

  private func rustRankModelIDs(query: String, catalog: [OpenCodeModel], limit: Int = 20) throws -> [String] {
    let modelsPayload: [[String: Any]] = catalog.map { m in
      [
        "provider_id": m.providerID,
        "model_id": m.modelID,
        "name": m.name,
        "provider_name": ModelProviderGroup.title(for: m.providerID),
      ]
    }
    let reqObj: [String: Any] = [
      "query": query,
      "models": modelsPayload,
      "limit": limit,
    ]
    let reqData = try JSONSerialization.data(withJSONObject: reqObj)
    let reqJson = String(decoding: reqData, as: UTF8.self)
    let outJson = try #require(OpenCodeCoreBridge.rankModels(requestJson: reqJson))
    let pairs = try #require(JSONSerialization.jsonObject(with: Data(outJson.utf8)) as? [[Any]])
    return pairs.compactMap { pair -> String? in
      guard let idx = pair.first as? Int, catalog.indices.contains(idx) else { return nil }
      return catalog[idx].id
    }
  }

  @Test func modelSearchParity() throws {
    guard OpenCodeCoreBridge.isAvailable else { return }

    let sonnet45 = OpenCodeModel(modelID: "claude-sonnet-4-5-20250514", providerID: "anthropic", name: "Claude Sonnet 4.5")
    let opus45 = OpenCodeModel(modelID: "claude-opus-4-5", providerID: "anthropic", name: "Claude Opus 4.5")
    let opus41 = OpenCodeModel(modelID: "claude-opus-4-1", providerID: "anthropic", name: "Claude Opus 4.1")
    let gpt45 = OpenCodeModel(modelID: "gpt-45", providerID: "openai", name: "GPT-45")
    let gpt5 = OpenCodeModel(modelID: "gpt-5", providerID: "openai", name: "GPT-5")
    let gemini25 = OpenCodeModel(modelID: "gemini-2-5-pro", providerID: "google", name: "Gemini 2.5 Pro")
    let gemini4 = OpenCodeModel(modelID: "gemini-4-argon", providerID: "google", name: "Gemini 4 Argon")
    let catalog = [sonnet45, opus45, opus41, gpt45, gpt5, gemini25, gemini4]

    // 1. Version hyphen-dot ("4.5") matches both in exact catalog order
    let versionCatalog = [sonnet45, opus45, opus41, gpt5, gemini25, gemini4]
    let swift45 = ModelSearch.rank(versionCatalog, query: "4.5").map(\.id)
    let rust45 = try rustRankModelIDs(query: "4.5", catalog: versionCatalog)
    #expect(swift45 == [sonnet45.id, opus45.id])
    #expect(rust45 == swift45)
    // With gpt-45 present, exact 4.5 matches still rank first in catalog order
    let rust45WithGpt45 = try rustRankModelIDs(query: "4.5", catalog: catalog)
    #expect(Array(rust45WithGpt45.prefix(2)) == [sonnet45.id, opus45.id])

    // 2. 3-char fuzzy subsequence ("snt", "gmn")
    let swiftSnt = ModelSearch.rank(catalog, query: "snt").map(\.id)
    let rustSnt = try rustRankModelIDs(query: "snt", catalog: catalog)
    #expect(swiftSnt == [sonnet45.id])
    #expect(rustSnt == swiftSnt)

    let swiftGmn = ModelSearch.rank(catalog, query: "gmn").map(\.id)
    let rustGmn = try rustRankModelIDs(query: "gmn", catalog: catalog)
    #expect(swiftGmn == [gemini25.id, gemini4.id])
    #expect(rustGmn == swiftGmn)

    // 3. No mid-number digit match ("14" does not match inside 20250514; "5" does not match inside "45")
    let swift14 = ModelSearch.rank(catalog, query: "14").map(\.id)
    let rust14 = try rustRankModelIDs(query: "14", catalog: catalog)
    #expect(swift14.isEmpty)
    #expect(rust14.isEmpty)

    let swift5 = ModelSearch.rank(catalog, query: "5").map(\.id)
    let rust5 = try rustRankModelIDs(query: "5", catalog: catalog)
    #expect(!swift5.contains(gpt45.id))
    #expect(!rust5.contains(gpt45.id))
    #expect(rust5.first == gpt5.id)
    #expect(rust5 == swift5)

    // 4. Tie order preserves catalog order both ways
    let pairA = [sonnet45, opus41]
    let pairB = [opus41, sonnet45]
    #expect(try rustRankModelIDs(query: "claude", catalog: pairA) == ModelSearch.rank(pairA, query: "claude").map(\.id))
    #expect(try rustRankModelIDs(query: "claude", catalog: pairB) == ModelSearch.rank(pairB, query: "claude").map(\.id))
    #expect(try rustRankModelIDs(query: "claude", catalog: pairA) == [sonnet45.id, opus41.id])
    #expect(try rustRankModelIDs(query: "claude", catalog: pairB) == [opus41.id, sonnet45.id])
  }
}
