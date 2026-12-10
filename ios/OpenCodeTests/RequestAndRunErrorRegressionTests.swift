import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
struct RequestAndRunErrorRegressionTests {
  private let server = OpenCodeServer(url: "http://127.0.0.1:9", username: "opencode", password: "pw")

  private func makeSession(_ id: String = "ses_1", directory: String = "/project", parentID: String? = nil) -> OpenCodeSession {
    OpenCodeSession(id: id, title: "Session", projectID: "p", directory: directory, updatedAt: Date(timeIntervalSince1970: 10), parentID: parentID)
  }

  private func makePermission(_ id: String = "per_1", sessionID: String = "ses_1") throws -> OpenCodePermissionRequest {
    try JSONDecoder().decode(
      OpenCodePermissionRequest.self,
      from: Data(#"{"id":"\#(id)","sessionID":"\#(sessionID)","action":"bash","resources":["ls"],"save":["bash:ls"]}"#.utf8)
    )
  }

  @Test func settledPermissionStaysUntilDismissedLocallyWithNoSecondPost() async throws {
    let perm = try makePermission()
    let replies = LockIsolated(0)
    let session = makeSession()
    var initial = SessionFeature.State(server: server, session: session, cachedItems: [])
    initial.familySessions = [session]
    initial.permissionRequests = [perm]
    initial.beginAnswering()

    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.openCodeClient.replyPermission = { _, _, _, _, _ throws(OpenCodeClientError) in
        replies.withValue { $0 += 1 }
        throw OpenCodeClientError(message: "No longer waiting", statusCode: 404, requestSettled: true)
      }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.permissionReplyTapped(perm.id, .once))
    await store.receive(\.requestResponseFinished)
    await store.receive(\.pendingRequestsResponse)

    #expect(store.state.permissionRequests.map(\.id) == [perm.id])
    #expect(store.state.requestErrors[perm.id] == "No longer waiting")
    #expect(store.state.requestDock.requestFailures[perm.id] == .settled)
    #expect(store.state.requestBar == .decline(.dismiss))

    // Allow Once sends nothing once settled.
    await store.send(.permissionReplyTapped(perm.id, .once))
    #expect(replies.value == 1)

    // Dismiss clears it locally with zero extra network calls.
    await store.send(.requestDismissTapped)
    #expect(store.state.permissionRequests.isEmpty)
    #expect(store.state.completedRequestIDs.contains(perm.id))
    #expect(replies.value == 1)
  }

  @Test func reply401WhileHealthyOrFollowedBySuccessfulReadSaysServerRefusedReply() async throws {
    let perm = try makePermission()
    let session = makeSession()

    // Case 1: streamIsHealthy == true immediately classifies 401 reply as refusedReplyMessage.
    var healthy = SessionFeature.State(server: server, session: session, cachedItems: [])
    healthy.streamIsHealthy = true
    healthy.familySessions = [session]
    healthy.permissionRequests = [perm]

    let store1 = TestStore(initialState: healthy) { SessionFeature() } withDependencies: {
      $0.openCodeClient.replyPermission = { _, _, _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: OpenCodeClientError.rejectedCredentialsMessage, statusCode: 401)
      }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [perm], forms: []) }
    }
    store1.exhaustivity = .off(showSkippedAssertions: false)
    await store1.send(.permissionReplyTapped(perm.id, .once))
    await store1.receive(\.requestResponseFinished)
    #expect(store1.state.requestErrors[perm.id] == OpenCodeClientError.refusedReplyMessage)
    #expect(store1.state.requestDock.requestFailures[perm.id] == .reply)
    await store1.receive(\.pendingRequestsResponse)

    // Case 2: streamIsHealthy == false initially, then follow-up GET /api/permission/request succeeds -> upgrades to refusedReplyMessage.
    var unhealthy = SessionFeature.State(server: server, session: session, cachedItems: [])
    unhealthy.streamIsHealthy = false
    unhealthy.familySessions = [session]
    unhealthy.permissionRequests = [perm]

    let store2 = TestStore(initialState: unhealthy) { SessionFeature() } withDependencies: {
      $0.openCodeClient.replyPermission = { _, _, _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: OpenCodeClientError.rejectedCredentialsMessage, statusCode: 401)
      }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [perm], forms: []) }
    }
    store2.exhaustivity = .off(showSkippedAssertions: false)
    await store2.send(.permissionReplyTapped(perm.id, .once))
    await store2.receive(\.requestResponseFinished)
    #expect(store2.state.requestErrors[perm.id] == OpenCodeClientError.rejectedCredentialsMessage)
    await store2.receive(\.pendingRequestsResponse)
    #expect(store2.state.requestErrors[perm.id] == OpenCodeClientError.refusedReplyMessage)
  }

  @Test func globalMcpFormUsesCapturedLocationDirectoryAndActiveChildWorktreeLoadsRequests() async throws {
    let root = makeSession("ses_root", directory: "/work/main")
    let activeChild = makeSession("ses_child_active", directory: "/work/wt-active", parentID: "ses_root")
    let idleChild = makeSession("ses_child_idle", directory: "/work/wt-idle", parentID: "ses_root")
    let childPerm = try makePermission("per_child", sessionID: activeChild.id)

    var globalForm = try JSONDecoder().decode(
      OpenCodeFormRequest.self,
      from: Data(#"{"id":"frm_mcp","sessionID":"global","title":"Auth","metadata":{"kind":"mcp-elicitation","server":"context7"},"fields":[{"key":"choice","type":"string","title":"Continue?"}]}"#.utf8)
    )
    globalForm.locationDirectory = "/private/work/captured"

    let queriedDirs = LockIsolated<[String]>([])
    let capturedReplyDir = LockIsolated<String?>(nil)

    var initial = SessionFeature.State(server: server, session: root, cachedItems: [])
    initial.familySessions = [root, activeChild, idleChild]
    initial.activeFamilySessionIDs = [activeChild.id]
    initial.formRequests = [globalForm]
    initial.formAnswers = [globalForm.id: ["choice": .string("yes")]]

    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.openCodeClient.replyForm = { _, _, _, _ in
        capturedReplyDir.setValue(FormLocationDirectory.current)
      }
      $0.openCodeClient.familyPendingRequests = { _, _, dir in
        queriedDirs.withValue { $0.append(dir) }
        return dir == "/work/wt-active"
          ? .init(permissions: [childPerm], forms: [])
          : .init(permissions: [], forms: [])
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.formSubmitTapped(globalForm.id))
    await store.receive(\.requestResponseFinished)
    await store.receive(\.pendingRequestsResponse)

    #expect(capturedReplyDir.value == "/private/work/captured")
    #expect(queriedDirs.value == ["/work/main", "/work/wt-active"], "Queries active worktree child without booting inactive historical worktrees")
    #expect(store.state.permissionRequests.map(\.id) == [childPerm.id])
  }

  @Test func freeLimitAndAllQuotaErrorsMapToSwitchModelWithResetCountdownAndUnmappedSummary() async throws {
    let fixture = WireFixture { request in
      if request.path.hasSuffix("/message") {
        return .json(status: 200, body: #"""
        {"data":[
          {"id":"msg_u","sessionID":"ses_1","type":"user","text":"Hello"},
          {"id":"msg_i","sessionID":"ses_1","type":"idle","outcome":"failed","time":{"created":1760000000000},"error":{"type":"provider.free-limit","message":"Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.","status":429,"retryAfterMs":37603000}}
        ]}
        """#)
      }
      return .status(404)
    }
    defer { fixture.close() }

    let items = try await OpenCodeClient.liveValue.transcript(fixture.server, "ses_1", 10)
    guard let error = items.compactMap({ item -> OpenCodeRunError? in
      if case let .runError(_, err) = item { return err }
      return nil
    }).first else {
      Issue.record("Expected decoded runError item, got \(items)")
      return
    }
    #expect(error.line == "Free usage limit reached")
    #expect(error.action == .switchModel)
    #expect(error.retryAfterMs == 37_603_000)
    #expect(error.resetAt == Date(timeIntervalSince1970: 1_760_037_603))
    let activeDisplay = error.displayLine(at: Date(timeIntervalSince1970: 1_760_000_000))
    #expect(activeDisplay == "Free usage limit reached · resets in 10h 27m")
    #expect(!activeDisplay.contains("provider.free-limit"))
    let expiredDisplay = error.displayLine(at: Date(timeIntervalSince1970: 1_760_100_000))
    #expect(expiredDisplay == "Free usage limit reached")

    let mappedLimits: [(String, String)] = [
      ("provider.free-limit", "Free usage limit reached"),
      ("provider.go-limit", "OpenCode Go usage limit reached"),
      ("provider.budget-limit", "Workspace usage limit reached"),
      ("provider.model-budget-limit", "Model spend limit reached"),
      ("provider.chatgpt-limit", "ChatGPT usage limit reached"),
      ("provider.chatgpt-workspace-limit", "ChatGPT usage limit reached"),
    ]
    for (kind, expectedLine) in mappedLimits {
      let item = OpenCodeRunError(type: kind, message: "Limit hit")
      #expect(item.line == expectedLine)
      #expect(item.action == .switchModel)
    }

    // Unmapped error surfaces cleaned human-readable message instead of generic "The run stopped with an error".
    let unmappedPlain = OpenCodeRunError(type: "unknown", message: "Error: Custom provider daily quota exceeded.")
    #expect(unmappedPlain.line == "Custom provider daily quota exceeded")
    let unmappedJson = OpenCodeRunError(type: "custom.failure", message: #"{"error":{"message":"Upstream gateway rejected token."}}"#)
    #expect(unmappedJson.line == "Upstream gateway rejected token")
    let unmappedEmpty = OpenCodeRunError(type: "custom.failure", message: "")
    #expect(unmappedEmpty.line == "The run stopped with an error")
    #expect(unmappedJson.details.contains("custom.failure"), "Raw error details remain intact for Copy Error")
  }
}