import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// Machine paths mirror opencode's `parseMachinePath` (every shared case: `MachinePathCasesTests`).
struct MachinePathTests {
  @Test func machineNamesPrefixAbsolutePaths() {
    #expect(MachinePath("lnx:/home/kmdr/out/video.mp4") == MachinePath(machine: "lnx", path: "/home/kmdr/out/video.mp4"))
    #expect(MachinePath(#"win:C:\Users\x\a.png"#)?.path == #"C:\Users\x\a.png"#)
    #expect(MachinePath("win:C:/Users/x/a.png")?.machine == "win")
    #expect(MachinePath("mac:~/a.png")?.path == "~/a.png")
    #expect(MachinePath("wrk_01JQ7:/workspace/a.txt")?.machine == "wrk_01JQ7")
    #expect(MachinePath("build-box-2:/tmp/a.log")?.machine == "build-box-2")
    #expect(MachinePath(String(repeating: "a", count: 63) + ":/a") != nil)
  }

  @Test func drivesLocalRelativeAndURLsAreNotMachinePaths() {
    for raw in [
      #"C:\Users\x\a.png"#, "C:/Users/x/a.png", "c:/a.png", "local:/tmp/a.png", "lnx:out/a.png", "lnx:", "win:C:",
      "https://example.com/a.png", "lnx://host/a.png", "Lnx:/a.png", "1nx:/a.png", "lnx_1:/a.png", "/tmp/a.png",
      "a.png", "SessionView.swift:42", String(repeating: "a", count: 64) + ":/a", #"win:\\host\share\a.png"#,
      #"win:\Users\a.png"#, "mac:~a.png", #"wrk_x:C:\a.png"#,
    ] {
      #expect(MachinePath(raw) == nil, "\(raw)")
    }
  }

  @Test func queriesSendDriveAndHomePathsWithForwardSlashes() {
    #expect(MachinePath(#"win:C:\Users\x\a.png"#)?.query == "win:C:/Users/x/a.png")
    #expect(MachinePath(#"win:~\a.png"#)?.query == "win:~/a.png")
    #expect(MachinePath("lnx:/home/k/a b.mp4")?.query == "lnx:/home/k/a b.mp4")
  }

  @Test func parentsAndNames() {
    #expect(MachinePath("lnx:/home/k/a.mp4")?.parent?.query == "lnx:/home/k")
    #expect(MachinePath("lnx:/a.mp4")?.parent?.query == "lnx:/")
    #expect(MachinePath("lnx:/")?.parent == nil)
    #expect(MachinePath("win:C:/a.png")?.parent?.query == "win:C:/")
    #expect(MachinePath(#"win:C:\Users\a.png"#)?.parent?.path == #"C:\Users"#)
    #expect(MachinePath("mac:~/a.png")?.parent?.query == "mac:~")
    #expect(MachinePath(#"win:C:\Users\a.png"#)?.name == "a.png")
  }

  @Test func agentReferencesRecognizeMachinePaths() {
    #expect(AgentFileReference.fromInlineCode("lnx:/home/kmdr/out/video.mp4")?.kind == .video)
    #expect(AgentFileReference.fromInlineCode(#"win:C:\Users\x\a.png"#)?.name == "a.png")
    #expect(AgentFileReference.fromInlineCode("lnx:/home/k/main.go:12") == AgentFileReference(path: "lnx:/home/k/main.go", line: 12))
    #expect(AgentFileReference.fromLink("lnx:/home/k/my%20clip.mp4")?.path == "lnx:/home/k/my clip.mp4")
    #expect(AgentFileReference.fromLink("mac:~/a.png")?.path == "mac:~/a.png")
    #expect(AgentFileReference.fromLink("lnx://host/a.png") == nil)
    #expect(AgentFileReference.fromLink(#"win:\Users\a.png"#) == nil)
    #expect(AgentFileReference.fromLink("mailto:kit@example.com") == nil)
  }

  @Test func machineFilesReadThroughTheMachineRoute() throws {
    let target = try #require(AgentFileReference(path: "lnx:/home/k/out/../video.mp4").target(in: "/Users/kit/app"))
    #expect(target.machine == MachinePath(machine: "lnx", path: "/home/k/video.mp4"))
    #expect(target.absolutePath == "lnx:/home/k/video.mp4")
    #expect(AgentImagePlan.isInside(target, directory: "/Users/kit/app"), "Starts no location, so it loads like a project file")
    #expect(AgentFileReference(path: #"win:C:\Users\x\a.png"#).target(in: nil)?.absolutePath == "win:C:/Users/x/a.png")
    #expect(AgentFileReference(path: "mac:~/a.png").target(in: "/Users/kit/app", home: "/Users/kit")?.absolutePath == "mac:~/a.png")
    #expect(!AgentFileReference(path: "lnx:/home/k/a.mp4").isRelativeForFallback)
    #expect(!AgentFileReference(path: "wrk_01JQ7:/workspace/a.txt").isRelativeForFallback)
    #expect(!AgentFileReference(path: #"win:C:\Users\x\a.png"#).isRelativeForFallback)
    // A document opened from a machine resolves its links on that machine.
    #expect(AgentFileReference(path: "img/a.png").target(in: "lnx:/home/k/docs", home: "/Users/kit")?.absolutePath == "lnx:/home/k/docs/img/a.png")
    #expect(AgentFileReference(path: "lnx:/").target(in: nil) == nil)

    let server = OpenCodeServer(url: "https://box.ts.net:4096", username: "opencode", password: "pw")
    let request = try #require(server.fileReadRequest(target))
    let url = try #require(request.url)
    #expect(url.path == "/api/experimental/machine/file/read")
    #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "path", value: "lnx:/home/k/video.mp4")])
    #expect(request.value(forHTTPHeaderField: "Authorization") == server.basicAuthorization)
  }

  @Test func existenceComesFromTheFoldersListing() async {
    let reference = AgentFileReference(path: "mac:~/a.png")
    let asked = LockIsolated<[String]>([])
    func check(_ list: @escaping @Sendable (String) throws(OpenCodeClientError) -> [OpenCodeMachineFile]) async -> AgentFileCheck {
      await withDependencies {
        $0.openCodeClient.listMachineFiles = { _, path throws(OpenCodeClientError) in
          asked.withValue { $0.append(path) }
          return try list(path)
        }
      } operation: {
        await AgentFileCheckClient.found(
          onMachine: MachinePath(machine: "mac", path: "~/a.png"), reference: reference,
          server: OpenCodeServer(url: "https://box", username: "opencode", password: "pw")
        )
      }
    }
    // The listing may expand `~`; the name decides.
    #expect(await check { _ in [.init(path: "mac:/Users/kit/a.png", isDirectory: false)] } == .found(reference))
    #expect(asked.value == ["mac:~"])
    #expect(await check { _ in [.init(path: "mac:/Users/kit/a.png", isDirectory: true)] } == .missing)
    #expect(await check { _ in [] } == .missing)
    #expect(await check { _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "gone", statusCode: 404) } == .missing)
    #expect(await check { _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "offline", statusCode: 503) } == .found(reference))
  }
}
