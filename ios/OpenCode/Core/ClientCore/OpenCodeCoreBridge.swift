import Foundation
#if canImport(OpenCodeCore)
import OpenCodeCore
#endif

/// Optional bridge to the native Rust `opencode_core` XCFramework
/// (`anomalyco/client-core-rs`).
///
/// When `OpenCodeCore` is linked (e.g. via `USE_CLIENT_CORE_RS=1`), `isAvailable`
/// verifies the C ABI version once and exposes typed helpers backed by Rust.
/// When not linked (default builds or app extensions such as `OpenCodeShare`),
/// `isAvailable` is `false` and every method returns `nil` so callers fall back
/// cleanly to Swift implementations.
nonisolated enum OpenCodeCoreBridge: Sendable {
  nonisolated struct ParsedPairingLink: Equatable, Sendable, Decodable {
    let code: String
    let urls: [String]
    let name: String?
  }

  nonisolated struct ParsedOrigin: Equatable, Sendable, Decodable {
    let scheme: String
    let host: String
    let port: UInt16?
    let canonical: String
  }

  nonisolated enum Route: String, Equatable, Sendable, Decodable {
    case loopback = "loopback"
    case tailscale = "tailscale"
    case localNetwork = "local_network"
    case internet = "internet"
  }

  #if canImport(OpenCodeCore)
  private static let abiVerified: Bool = {
    do {
      try OpenCodeCore.verifyABI()
      return true
    } catch {
      return false
    }
  }()
  #endif

  static var isAvailable: Bool {
    #if canImport(OpenCodeCore)
    abiVerified
    #else
    false
    #endif
  }

  static func parsePairingLink(_ input: String) -> ParsedPairingLink? {
    #if canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.parsePairingLink(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedPairingLink.self, from: data)
    #else
    return nil
    #endif
  }

  static func normalizeOrigin(_ input: String) -> ParsedOrigin? {
    #if canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.normalizeOrigin(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedOrigin.self, from: data)
    #else
    return nil
    #endif
  }

  static func classifyRoute(_ input: String) -> Route? {
    #if canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.classifyRoute(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(Route.self, from: data)
    #else
    return nil
    #endif
  }

  static func allowsInsecureHttp(_ url: String) -> Bool? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.allowsInsecureHttp(url)
    #else
    return nil
    #endif
  }

  static func serverPersistenceID(profileJson: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.serverPersistenceId(profileJson: profileJson)
    #else
    return nil
    #endif
  }

  static func evaluateRetry(requestJson: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.evaluateRetry(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func mergeTranscript(requestJson: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.mergeTranscript(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func parseMarkdown(_ input: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.parseMarkdown(input)
    #else
    return nil
    #endif
  }

  static func healMarkdownTail(_ input: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.healMarkdownTail(input)
    #else
    return nil
    #endif
  }

  static func highlightCode(_ code: String, language: String? = nil) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.highlightCode(code, language: language)
    #else
    return nil
    #endif
  }

  static func parseUnifiedDiff(_ patch: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.parseUnifiedDiff(patch)
    #else
    return nil
    #endif
  }

  static func diffPreviewLines(_ patch: String, limit: Int) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.diffPreviewLines(patch, limit: limit)
    #else
    return nil
    #endif
  }

  static func rankModels(requestJson: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.rankModels(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func detectAutocomplete(requestJson: String) -> String? {
    #if canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.detectAutocomplete(requestJson: requestJson)
    #else
    return nil
    #endif
  }
}
