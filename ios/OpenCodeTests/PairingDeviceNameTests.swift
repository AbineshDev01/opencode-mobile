import Foundation
import Testing
@testable import OpenCode

/// The pairing response's optional `device: { name }` names a newly paired computer.
struct PairingDeviceNameTests {
  private func decode(_ json: String) throws -> OpenCodeClient.PairingSessionPayload {
    try JSONDecoder().decode(OpenCodeClient.PairingSessionPayload.self, from: Data(json.utf8))
  }

  @Test
  func readsTheDeviceNameWhenTheServerReportsOne() throws {
    #expect(try decode(#"{"token":"t","device":{"name":"  Kit’s MacBook Pro "}}"#).deviceName == "Kit’s MacBook Pro")
  }

  @Test(arguments: [
    #"{"token":"t"}"#,
    #"{"token":"t","device":null}"#,
    #"{"token":"t","device":{}}"#,
    #"{"token":"t","device":{"name":""}}"#,
    #"{"token":"t","device":{"name":42}}"#,
    #"{"token":"t","device":"mac"}"#,
  ])
  func todaysServersAndOddDevicesStillPair(json: String) throws {
    let payload = try decode(json)
    #expect(payload.token == "t")
    #expect(payload.deviceName == nil)
  }

  @Test
  func aNameTheUserGaveWinsOverTheReportedOne() {
    let saved = OpenCodeServer(url: "https://abc.opentunnel.xyz", username: "opencode", password: "1780000000.old", name: "Desk")
    var paired = OpenCodeServer(url: saved.url, username: "opencode", password: "1790000000.new")
    paired.name = "Kit’s MacBook Pro"
    #expect(paired.keepingLocalSettings(of: [saved]).name == "Desk")
    var unnamed = saved
    unnamed.name = nil
    #expect(paired.keepingLocalSettings(of: [unnamed]).name == "Kit’s MacBook Pro")
    #expect(paired.keepingLocalSettings(of: []).name == "Kit’s MacBook Pro")
  }

  @Test
  func serverInfoHostnameNamesAnUnnamedPairedServerWithoutOverwritingExplicitNames() async throws {
    let fixture = WireFixture { request in
      switch request.route {
      case "GET /auth/connect/no-device":
        return .json(status: 200, body: #"{"token":"1790000000.sig"}"#)
      case "GET /auth/connect/with-device":
        return .json(status: 200, body: #"{"token":"1790000000.sig","device":{"name":"Olive’s Mac"}}"#)
      case "GET /api/info":
        return .json(status: 200, body: #"{"version":"2.0.0","pid":123,"hostname":"olive-box"}"#)
      default:
        return .status(404)
      }
    }
    defer { fixture.close() }

    let unnamedLink = try #require(OpenCodePairingLink.decode("opencode-ios://pair?code=no-device&url=\(fixture.server.url)"))
    let fromHostname = try await OpenCodeClient.liveValue.redeemPairing(unnamedLink)
    // Kept in reportedHostname rather than pretending to be a user-chosen name.
    #expect(fromHostname.name == nil)
    #expect(fromHostname.reportedHostname == "Olive Box")
    #expect(fromHostname.defaultName == "Olive Box")
    #expect(fromHostname.friendlyName == "Olive Box")

    // Re-pairing an already-named saved server keeps the user's custom name.
    let saved = OpenCodeServer(url: fromHostname.url, username: "opencode", password: "old", name: "My Custom Box")
    let keptCustom = fromHostname.keepingLocalSettings(of: [saved])
    #expect(keptCustom.name == "My Custom Box")
    #expect(keptCustom.friendlyName == "My Custom Box")

    // Re-pairing an unnamed server lets a freshly updated reportedHostname or a new Console link.name win.
    let oldReported = OpenCodeServer(url: fromHostname.url, username: "opencode", password: "old", reportedHostname: "Old Box")
    #expect(fromHostname.keepingLocalSettings(of: [oldReported]).reportedHostname == "Olive Box")
    #expect(fromHostname.keepingLocalSettings(of: [oldReported]).friendlyName == "Olive Box")

    // Device name and explicit link name both win over /api/info reportedHostname.
    let deviceLink = try #require(OpenCodePairingLink.decode("opencode-ios://pair?code=with-device&url=\(fixture.server.url)"))
    let fromDevice = try await OpenCodeClient.liveValue.redeemPairing(deviceLink)
    #expect(fromDevice.name == "Olive’s Mac")
    #expect(fromDevice.friendlyName == "Olive’s Mac")
    #expect(fromDevice.reportedHostname == "Olive Box")

    let namedLink = try #require(OpenCodePairingLink.decode("opencode-ios://pair?code=no-device&url=\(fixture.server.url)&name=Work"))
    let fromLink = try await OpenCodeClient.liveValue.redeemPairing(namedLink)
    #expect(fromLink.name == "Work")
    #expect(fromLink.friendlyName == "Work")
    #expect(fromLink.keepingLocalSettings(of: [oldReported]).name == "Work")
  }

  @Test
  func legacySavedServerWithoutReportedHostnameDecodesCleanly() throws {
    let legacy = #"{"url":"https://18272ed1b352d8aa.opentunnel.xyz","username":"opencode","password":"pw"}"#
    let decoded = try JSONDecoder().decode(OpenCodeServer.self, from: Data(legacy.utf8))
    #expect(decoded.reportedHostname == nil)
    #expect(decoded.friendlyName == "OpenCode Server")
  }

  @Test
  func hostnameCleaningSkipsBlankIPsCloudIPsLocalhostAndOpenTunnel() {
    #expect(OpenCodeServer.displayName(fromHostname: "olive-box") == "Olive Box")
    #expect(OpenCodeServer.displayName(fromHostname: "MacBook-Pro.local.") == "MacBook Pro")
    #expect(OpenCodeServer.displayName(fromHostname: "dev_server.tail1234.ts.net") == "Dev Server")
    #expect(OpenCodeServer.displayName(fromHostname: "   ") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "localhost") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "localhost.localdomain") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "192.168.1.5") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "::1") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "ip-10-0-0-5") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "ip-172-31-42-9.us-east-2.compute.internal") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "IP-192-168-0-1") == nil)
    #expect(OpenCodeServer.displayName(fromHostname: "18272ed1b352d8aa.opentunnel.xyz") == nil)
  }
}
