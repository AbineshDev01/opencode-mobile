import Foundation
import XCTest
@testable import OpenCode

/// opencode's shared machine and workspace path cases (`packages/util/test/fixtures/machine-paths.json`),
/// copied verbatim: `url` is the `path` query the machine file routes get.
nonisolated final class MachinePathCasesTests: XCTestCase {
  private struct Cases: Decodable {
    var cases: [Case]
  }

  private struct Case: Decodable {
    var text: String
    var machine: String?
    var path: String?
    var url: String?
  }

  func testSharedCases() throws {
    let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "machine-paths", withExtension: "json"))
    let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file)).cases
    XCTAssertEqual(cases.count, 51)
    let server = OpenCodeServer(url: "https://box.ts.net:4096", username: "opencode", password: "pw")
    for item in cases {
      let parsed = MachinePath(item.text)
      guard let url = item.url else {
        XCTAssertNil(parsed, item.text)
        XCTAssertNil(AgentFileReference.fromLink(item.text)?.target(in: nil)?.machine, item.text)
        continue
      }
      XCTAssertEqual(parsed, item.machine.flatMap { machine in item.path.map { MachinePath(machine: machine, path: $0) } }, item.text)
      let request = try XCTUnwrap(parsed.flatMap { server.machineFileReadRequest(path: $0.query) }, item.text)
      let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
      XCTAssertEqual(query, [URLQueryItem(name: "path", value: url)], item.text)
    }
  }
}
