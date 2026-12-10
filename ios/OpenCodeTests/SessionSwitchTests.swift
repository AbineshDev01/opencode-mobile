import ComposableArchitecture
import Foundation
import PhotosUI
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

@MainActor
struct SessionSwitchTests {
  private let server = OpenCodeServer(url: "https://switch.example", username: "", password: "")
  private func session(_ id: String, parent: String? = nil) -> OpenCodeSession {
    .init(id: id, title: id, projectID: "project", directory: "/project", updatedAt: Date(timeIntervalSince1970: 10), parentID: parent)
  }

  private func state(listed: Bool = true) -> HomeFeature.State {
    let root = session("root"), other = session("other"), child = session("child", parent: "root")
    var home = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [root, other], activeSessionIDs: [child.id]))
    home.transcriptCache = [root.id: [.userText(id: "message", text: "Inspect the build")], other.id: []]
    home.sessionDetail = home.makeDetail(for: root, cachedItems: home.transcriptCache[root.id])
    home.sessionDetail?.familySessions = [root, child]
    home.sessionDetail?.activeFamilySessionIDs = [child.id]
    home.sessionDetail?.shells = [.init(id: "shell", command: "bun run preview", sessionID: root.id, isUserCommand: true, isListed: listed)]
    let model = OpenCodeModel(modelID: "example-model", providerID: "example", name: "Example", contextLimit: 100_000)
    home.sessionDetail?.models = [model]
    home.sessionDetail?.contextUsage = .init(tokens: 80_000, model: model.ref)
    home.sessionDetail?.queuedInputs = [.init(id: "queued", text: "Check the result", delivery: .queue)]
    home.sessionDetail?.hasLoadedPendingRequests = true
    home.sessionDetail?.permissionRequests = [.init(id: "permission", sessionID: root.id, action: "read", resources: ["/project/file"])]
    return home
  }

  @Test(arguments: [true, false])
  func switchBackSeedsFirstStateAndAuthoritativeRefreshRemovesEndedWork(listed: Bool) async {
    let store = TestStore(initialState: state(listed: listed)) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    let firstID = store.state.sessionDetail?.navigationID
    await store.send(.sessionTapped("other"))
    #expect(store.state.sessionDetail?.hasBackgroundWork == false)
    await store.send(.sessionTapped("root"))
    // No task, frame callback, or response has run for this new visit.
    #expect(store.state.sessionDetail?.navigationID != firstID)
    #expect(store.state.sessionDetail?.activeSubagents.map(\.id) == ["child"])
    #expect(store.state.sessionDetail?.backgroundShells.map(\.id) == ["shell"])
    #expect(store.state.sessionDetail?.contextFraction == 0.8)
    #expect(store.state.sessionDetail?.queuedInputs.map(\.id) == ["queued"])
    #expect(store.state.sessionDetail?.permissionRequests.map(\.id) == ["permission"])
    #expect(store.state.sessionDetail?.hasRenderedFirstContentFrame == false)
    await store.send(.sessionDetail(.presented(.shellsResponse(sessionID: "root", .failure(.init(message: "offline"))))))
    #expect(store.state.sessionDetail?.backgroundShells.count == 1)
    await store.send(.sessionDetail(.presented(.shellsResponse(sessionID: "root", .success([])))))
    #expect(store.state.sessionDetail?.backgroundShells.isEmpty == true)
    await store.send(.sessionDetail(.presented(.familyResponse(.success(.init(sessions: [session("root")], activeSessionIDs: []))))))
    #expect(store.state.sessionDetail?.hasBackgroundWork == false)
    await store.skipInFlightEffects()
  }

  @Test func offscreenShellExitAndQueueCancellationDoNotResurrectOnReturn() async {
    let store = TestStore(initialState: state()) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    await store.send(.serverEvent(.shellEnded(shellID: "shell")))
    await store.send(.serverEvent(.inputCancelled(sessionID: "root", inputID: "queued")))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.backgroundShells.isEmpty == true)
    #expect(store.state.sessionDetail?.queuedInputs.isEmpty == true)
    await store.skipInFlightEffects()
  }

  @Test func offscreenHistoryRefreshKeepsTheUnfinishedReplyForReopening() async throws {
    var home = state()
    home.activeSessionIDs.insert("root")
    let user = OpenCodeTranscriptItem.userText(id: "message", text: "Inspect the build")
    let stale = OpenCodeTranscriptItem.assistantMarkdown(id: "reply-text-0", blocks: [])
    let partial = OpenCodeTranscriptItem.assistantMarkdown(id: "reply-text-1", blocks: OpenCodeMarkdownBlock.blocks(from: "Checking"), inProgress: true)
    home.sessionDetail?.items = [user, stale, partial]
    home.sessionDetail = home.makeDetail(for: session("other"), cachedItems: [])
    #expect(home.transcriptCache["root"] == [user, stale, partial])
    home.backgroundTranscriptReads["root"] = .delayed
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.cachedTranscriptRefreshed(sessionID: "root", items: [user]))
    #expect(store.state.backgroundTranscriptReads["root"] == nil)
    await store.send(.sessionTapped("root"))
    let reopened = try #require(store.state.sessionDetail)
    #expect(reopened.items == [user, partial])
    await store.skipInFlightEffects()
  }

  private func form(_ id: String = "form", owner: String = "root") throws -> OpenCodeFormRequest {
    try JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"{"id":"\#(id)","sessionID":"\#(owner)","title":"Questions","metadata":{"kind":"question"},"fields":[{"key":"first","type":"string","title":"First"},{"key":"second","type":"string","title":"Second"}]}"#.utf8))
  }

  @Test(arguments: [true, false])
  func restoredFormsAcceptEditsImmediatelyAndKeepPartialAnswers(partial: Bool) async throws {
    var home = state()
    let request = try form()
    home.sessionDetail?.formRequests = [request]
    if partial {
      home.sessionDetail?.formAnswers[request.id] = ["first": .string("In progress")]
      home.sessionDetail?.questionPageIndices[request.id] = 1
    }
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.formAnswers[request.id] == (partial ? ["first": .string("In progress")] : request.defaultAnswers))
    #expect(store.state.sessionDetail?.questionPageIndices[request.id] == (partial ? 1 : nil))
    await store.send(.sessionDetail(.presented(.formValueChanged(formID: request.id, key: "second", value: .string("Edited before refresh")))))
    #expect(store.state.sessionDetail?.formAnswers[request.id]?["second"] == .string("Edited before refresh"))
    await store.send(.sessionTapped("other"))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.formAnswers[request.id]?["second"] == .string("Edited before refresh"))
    await store.skipInFlightEffects()
  }

  @Test func switchingAwayKeepsTheBarsWordsForEachRequest() async throws {
    var home = state()
    let request = try form()
    home.sessionDetail?.formRequests = [request]
    home.sessionDetail?.answerDrafts = ["\(request.id)/second": "Half typed"]
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.answerDrafts == ["\(request.id)/second": "Half typed"])
    await store.skipInFlightEffects()
  }

  @Test(arguments: [true, false])
  func attentionRefreshClearsSettledOffscreenRequestsButKeepsGlobalForms(stillPending: Bool) async throws {
    var home = state()
    home.sessionDetail?.formRequests = [try form(), try form("global-form", owner: "global")]
    // A cached child must use its family's root when checking attention.
    var child = home.sessionDetail!
    child.session = session("child", parent: "root")
    home.sessionSnapshots["child"] = .init(child)
    home.sessionSnapshotOrder = ["child"]
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    await store.send(.attentionRefreshed(stillPending ? ["root"] : []))
    for id in ["root", "child"] {
      #expect(store.state.sessionSnapshots[id]?.permissions.count == (stillPending ? 1 : 0))
      #expect(store.state.sessionSnapshots[id]?.forms.map(\.id) == (stillPending ? ["form", "global-form"] : ["global-form"]))
    }
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.permissionRequests.count == (stillPending ? 1 : 0))
    #expect(store.state.sessionDetail?.formRequests.map(\.id) == (stillPending ? ["form", "global-form"] : ["global-form"]))
    await store.skipInFlightEffects()
  }

  @Test func leavingAChildUpdatesTheCachedRootsFamilyRequests() async throws {
    var home = state()
    home.sessionDetail?.formRequests = [try form()]
    home.rememberSession()
    home.sessionDetail?.session = session("child", parent: "root")
    home.sessionDetail?.familyRootID = "root"
    home.sessionDetail?.completedRequestIDs = ["permission", "form"]
    let freshFamily = [session("root"), session("child", parent: "root"), session("new-child", parent: "root")]
    home.sessionDetail?.familySessions = freshFamily
    home.sessionDetail?.familyReadAt = Date(timeIntervalSince1970: 200)
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    // The authoritative family read settles requests while viewing the child.
    await store.send(.sessionDetail(.presented(.pendingRequestsResponse(sessionID: "child", .success(.init(permissions: [], forms: []))))))
    await store.send(.sessionTapped("other"))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.permissionRequests.isEmpty == true)
    #expect(store.state.sessionDetail?.formRequests.isEmpty == true)
    #expect(store.state.sessionDetail?.completedRequestIDs == ["permission", "form"])
    #expect(store.state.sessionDetail?.familySessions == freshFamily)
    #expect(store.state.sessionDetail?.familyReadAt == Date(timeIntervalSince1970: 200))
    #expect(store.state.sessionDetail?.hasLoadedPendingRequests == true)
    await store.skipInFlightEffects()
  }

  @Test(arguments: [true, false])
  func returningToAChildDoesNotRestorePromotedQueuedInputs(inTranscript: Bool) async {
    var home = state()
    var child = home.sessionDetail!
    child.session = session("child", parent: "root")
    child.queuedInputs.append(.init(id: "still-queued", text: "Later", delivery: .queue))
    for id in ["queued", "still-queued"] {
      child.pendingPromptPositions[id] = .init(precedingPromptIDs: [], precedingMessageIDs: [], requestEpoch: 1)
    }
    home.sessionSnapshots["child"] = .init(child)
    home.sessionSnapshotOrder = ["child"]
    home.sessionDetail?.familyTranscriptCache["child"] = inTranscript ? [.userText(id: "queued", text: "Check the result")] : []
    home.sessionDetail?.promotedPromptIDs = inTranscript ? [] : ["queued"]
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.getSession = { _, id in await self.session(id, parent: "root") }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.message = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Missing", statusCode: 404)
      }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.familyPicked("child"))))
    #expect(store.state.sessionDetail?.queuedInputs.map(\.id) == ["still-queued"])
    #expect(Set(store.state.sessionDetail?.pendingPromptPositions.keys.map { $0 } ?? []) == ["still-queued"])
    await store.skipInFlightEffects()
  }

  @Test func switchingBackKeepsThePickedModel() async {
    let model = OpenCodeModel(modelID: "picked-model", providerID: "example", name: "Picked")
    let store = TestStore(initialState: state()) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.modelPicked(model))))
    await store.send(.sessionTapped("other"))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.currentModel == model.ref)
    #expect(store.state.sessionDetail?.pendingModel == model.ref, "Still waiting for the next send")
    await store.skipInFlightEffects()
  }

  /// A pick heard for a session whose screen hasn't opened yet (the voice
  /// delegator's new session, refused its model) is where that screen starts.
  @Test func aPickHeardBeforeItsSessionOpensIsWhereItsScreenStarts() async {
    let model = OpenCodeModelRef(id: "picked-model", providerID: "example")
    var home = state()
    var voice = VoiceFeature.State(server: server, session: session("root"))
    voice.phase = .live
    home.sessionDetail?.voice = voice
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.continuousClock = ImmediateClock()
      $0.voiceCall.retarget = {}
      $0.voiceCall.updateInstructions = { _, _ in }
      $0.voiceWork.recentMessages = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.voice(.presented(.delegate(.pickWaiting(sessionID: "other", model)))))))
    #expect(store.state.sessionDetail?.pendingModel == nil, "Not this screen's")
    await store.send(.sessionTapped("other"))
    #expect(store.state.sessionDetail?.session?.id == "other")
    #expect(store.state.sessionDetail?.currentModel == model)
    #expect(store.state.sessionDetail?.pendingModel == model)
    #expect(store.state.waitingPicks.isEmpty)
    #expect(store.state.sessionDetail?.voice?.pendingModel == model, "The call follows with it")
    await store.skipInFlightEffects()
  }

  /// The voice delegator switching a session visited before (whose pick was
  /// waiting) replaces the pick in its snapshot and any pick waiting for a
  /// screen that hasn't opened.
  @Test func aDelegatorSwitchReachesOffScreenSessions() async {
    @Shared(.recentModelIDs) var recents
    defer { $recents.withLock { $0 = [] } }
    let picked = OpenCodeModel(modelID: "picked-model", providerID: "example", name: "Picked")
    let switched = OpenCodeModelRef(id: "switched-model", providerID: "example")
    let waiting = OpenCodeModelRef(id: "waiting-model", providerID: "example")
    var home = state()
    var voice = VoiceFeature.State(server: server, session: session("root"))
    voice.phase = .live
    home.sessionDetail?.voice = voice
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.continuousClock = ImmediateClock()
      $0.voiceCall.retarget = {}
      $0.voiceCall.updateInstructions = { _, _ in }
      $0.voiceWork.recentMessages = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.modelPicked(picked))))
    await store.send(.sessionTapped("other"))
    #expect(store.state.sessionSnapshots["root"]?.pendingModel == picked.ref)
    await store.send(.sessionDetail(.presented(.voice(.presented(.delegate(.modelSwitched(sessionID: "root", switched)))))))
    await store.send(.sessionDetail(.presented(.voice(.presented(.delegate(.pickWaiting(sessionID: "new", waiting)))))))
    await store.send(.sessionDetail(.presented(.voice(.presented(.delegate(.modelSwitched(sessionID: "new", switched)))))))
    #expect(store.state.waitingPicks.isEmpty)
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.currentModel == switched)
    #expect(store.state.sessionDetail?.pendingModel == nil)
    await store.skipInFlightEffects()
  }

  /// A model a send applied reaches the list's copy of its session.
  @Test func anAppliedModelReachesTheList() async {
    let model = OpenCodeModelRef(id: "picked-model", providerID: "example")
    let store = TestStore(initialState: state()) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.modelApplied(sessionID: "root", model))))
    #expect(store.state.sessions.first { $0.id == "root" }?.model == model)
  }

  @Test func aPinnedRequestKeepsItsPinAcrossASwitch() async throws {
    var home = state()
    home.sessionDetail?.formRequests = [try form()]
    home.sessionDetail?.selectedRequestID = "permission"
    #expect(home.sessionDetail?.dockRequestID == "permission")
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    #expect(store.state.sessionSnapshots["root"]?.selectedRequest == "permission")
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.selectedRequestID == "permission")
    #expect(store.state.sessionDetail?.dockRequestID == "permission")
    await store.skipInFlightEffects()
  }

  @Test func aPinRestoresOnlyWhileItsRequestIsCached() async throws {
    var home = state()
    home.sessionDetail?.formRequests = [try form()]
    home.sessionDetail?.selectedRequestID = "permission"
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    // Off screen, the root stopped waiting: its cached requests and pin go.
    await store.send(.attentionRefreshed([]))
    #expect(store.state.sessionSnapshots["root"]?.selectedRequest == nil)
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.selectedRequestID == nil)
    await store.skipInFlightEffects()
  }

  @Test func aChildsPinSyncsToTheCachedRoot() async throws {
    var home = state()
    home.sessionDetail?.formRequests = [try form()]
    home.rememberSession()
    home.sessionDetail?.session = session("child", parent: "root")
    home.sessionDetail?.familyRootID = "root"
    home.sessionDetail?.selectedRequestID = "permission"
    home.rememberSession()
    #expect(home.sessionSnapshots["root"]?.selectedRequest == "permission")
  }

  @Test func deletingASubagentClearsItsCachedRequestsAndPin() async throws {
    var home = state()
    home.sessionDetail?.permissionRequests.append(.init(id: "child-permission", sessionID: "child", action: "shell", resources: ["ls"]))
    home.sessionDetail?.formRequests = [try form("child-form", owner: "child")]
    home.sessionDetail?.formAnswers["child-form"] = ["first": .string("Draft")]
    home.sessionDetail?.selectedRequestID = "child-permission"
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    // Cached while another session is open.
    await store.send(.sessionTapped("other"))
    #expect(store.state.sessionSnapshots["root"]?.selectedRequest == "child-permission")
    await store.send(.serverEvent(.sessionDeleted(sessionID: "child")))
    let cached = try #require(store.state.sessionSnapshots["root"])
    #expect(cached.permissions.map(\.id) == ["permission"])
    #expect(cached.forms.isEmpty)
    #expect(cached.formAnswers.isEmpty)
    #expect(cached.selectedRequest == nil)
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.dockRequestID == "permission")
    await store.skipInFlightEffects()
  }

  @Test func deletingAnUnlistedSubagentThatAsksReachesTheOpenSession() async throws {
    var home = state()
    // The child asked before the family read listed it.
    home.sessionDetail?.familySessions = [session("root")]
    home.sessionDetail?.permissionRequests.append(.init(id: "late-permission", sessionID: "late-child", action: "shell", resources: ["ls"]))
    home.sessionDetail?.selectedRequestID = "late-permission"
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.serverEvent(.sessionDeleted(sessionID: "late-child")))
    await store.receive(\.sessionDetail.presented.familySessionDeleted)
    #expect(store.state.sessionDetail?.permissionRequests.map(\.id) == ["permission"])
    #expect(store.state.sessionDetail?.selectedRequestID == nil)
    await store.skipInFlightEffects()
  }

  @Test func deletedChildLeavesEveryCachedFamily() async {
    let store = TestStore(initialState: state()) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionTapped("other"))
    await store.send(.serverEvent(.sessionDeleted(sessionID: "child")))
    await store.send(.sessionTapped("root"))
    #expect(store.state.sessionDetail?.familySessions.map(\.id) == ["root"])
    #expect(store.state.sessionDetail?.activeSubagents.isEmpty == true)
    await store.skipInFlightEffects()
  }

  @Test func openingASubagentAndReturningKeepsTheParentsChrome() async {
    var home = state()
    home.sessionDetail?.familyTranscriptCache["child"] = []
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.getSession = { _, id in await self.session(id, parent: "root") }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.message = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Missing", statusCode: 404)
      }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
      $0.openCodeClient.contextUsage = { _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.familyPicked("child"))))
    #expect(store.state.sessionSnapshots["root"]?.shells.count == 1)
    await store.send(.sessionDetail(.presented(.familyPicked("root"))))
    #expect(store.state.sessionDetail?.backgroundShells.count == 1)
    #expect(store.state.sessionDetail?.contextFraction == 0.8)
    await store.skipInFlightEffects()
  }

  @Test func catchUpAndItsPreviewUseTheSameCachedChrome() async {
    var home = state()
    defer { home.$manuallyUnreadSessionKeys.withLock { $0 = [] } }
    home.sessionDetail = home.makeDetail(for: session("other"), cachedItems: [])
    home.markUnreadLocally(session("root"))
    home.connectionStatus = .reconnecting
    home.lastKnownActivityDeadline = .distantFuture
    home.markReadLocally(session("other"))
    home.activeSessionIDs = []
    let preview = CatchUpPreviewStores().store(for: session("root"), in: home)
    #expect(preview.backgroundShells.count == 1)
    #expect(preview.contextFraction == 0.8)
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.catchUpTapped)
    #expect(store.state.sessionDetail?.session?.id == "root")
    #expect(store.state.sessionDetail?.backgroundShells.count == 1)
    #expect(store.state.sessionDetail?.contextFraction == 0.8)
    #expect(store.state.sessionDetail?.readsOnView == false)
    await store.skipInFlightEffects()
  }

  @Test func cacheIsBoundedAndDoesNotCrossDirectoriesOrServers() {
    var home = state()
    for index in 0..<12 {
      let next = session("session-\(index)")
      home.sessions.append(next)
      home.sessionDetail = home.makeDetail(for: next, cachedItems: [])
    }
    #expect(home.sessionSnapshots.count == HomeFeature.transcriptMemoryLimit)
    #expect(home.sessionSnapshots["root"] == nil)
    let current = home.sessionDetail!.session!
    home.rememberSession()
    var moved = current
    moved.directory = "/another-project"
    let detail = home.makeDetail(for: moved, cachedItems: [])
    #expect(detail.familyReadAt == nil)
    let fresh = HomeFeature.State(server: .init(url: "https://other.example", username: "", password: ""), snapshot: .init(projects: [], sessions: [current], activeSessionIDs: []))
    #expect(fresh.sessionSnapshots.isEmpty)
  }

  @Test(arguments: [2.0, 6.0])
  func recentFamilyAndModelCatalogAreReusedButShellsAlwaysRelist(age: TimeInterval) async {
    var home = state()
    home.sessionDetail?.familyReadAt = Date(timeIntervalSince1970: 100)
    home.sessionDetail = home.makeDetail(for: session("other"), cachedItems: [])
    var detail = home.makeDetail(for: session("root"), cachedItems: [])
    detail.initialTranscriptIsFresh = true
    let families = LockIsolated(0), shells = LockIsolated(0)
    let store = TestStore(initialState: detail) { SessionFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 100 + age)
      $0.dictation.prepare = {}
      $0.openCodeClient.sessionFamily = { _, root in
        families.withValue { $0 += 1 }
        return .init(sessions: [root], activeSessionIDs: [])
      }
      $0.openCodeClient.runningShells = { _, directory in
        #expect(directory == "/project")
        shells.withValue { $0 += 1 }
        return []
      }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in
        Issue.record("A warm visit must reuse the catalog")
        return .init(models: [])
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.firstContentFrameRendered)
    await store.receive(\.shellsResponse)
    if age >= 5 { await store.receive(\.familyResponse) }
    #expect(families.value == (age < 5 ? 0 : 1))
    #expect(shells.value == 1)
    await store.skipInFlightEffects()
  }

  @Test func catchUpOrASidebarTakingOverTheOpenDrawerLetsNoticesShowAgain() async {
    var home = state()
    defer { home.$manuallyUnreadSessionKeys.withLock { $0 = [] } }
    home.sessionDetail = home.makeDetail(for: session("other"), cachedItems: [])
    home.markUnreadLocally(session("root"))
    home.markReadLocally(session("other"))
    home.activeSessionIDs = []
    home.isDrawerOpen = true
    let store = TestStore(initialState: home) { HomeFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.catchUpTapped)
    #expect(store.state.catchUp != nil)
    #expect(!store.state.isDrawerOpen, "Catch Up closes the drawer without it arriving shut")
    await store.skipInFlightEffects()

    let sidebar = TestStore(initialState: HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [], activeSessionIDs: []))) {
      HomeFeature()
    }
    await sidebar.send(.sessionDrawerArrived(isOpen: true)) { $0.isDrawerOpen = true }
    await sidebar.send(.drawerLabelAvailabilityChanged(false)) {
      $0.showsDrawerLabel = false
      $0.isDrawerOpen = false
    }
  }

  @Test func uncachedTapDefersViewReceiptUntilFirstContentFrame() async {
    let target = OpenCodeSession(
      id: "uncached",
      title: "Uncached",
      projectID: "p",
      directory: "/project",
      updatedAt: Date(timeIntervalSince1970: 50),
      idleMilliseconds: 5_000,
      viewedMilliseconds: 1_000
    )
    let viewed = LockIsolated<[String]>([])
    let prefetched = LockIsolated<[String]>([])
    var initial = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [session("root"), target], activeSessionIDs: [])
    )
    initial.connectionStatus = .connected
    let items: [OpenCodeTranscriptItem] = [.userText(id: "u1", text: "Hello")]
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.dictation.prepare = {}
      $0.openCodeClient.transcript = { _, sessionID, _ in
        if sessionID != target.id { prefetched.withValue { $0.append(sessionID) } }
        return items
      }
      $0.openCodeClient.viewSession = { _, sessionID, _ in
        viewed.withValue { $0.append(sessionID) }
      }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sessionTapped(target.id))
    await store.receive(\.selectedTranscriptResponse)
    await store.receive(\.sessionDetail.transcriptResponse)
    await store.receive(\.sessionDetail.acceptedTranscriptUpdated)

    #expect(viewed.value.isEmpty, "POST /view must stay off the wire until the first content frame renders")
    #expect(prefetched.value.isEmpty, "Uncached acceptedTranscriptUpdated must withhold neighbor prefetch until Frame 1")
    #expect(store.state.locallyViewedMilliseconds[target.id] == nil, "Local read mark must wait for Frame 1 alongside POST /view")
    #expect(store.state.sessionDetail?.awaitsInitialViewReceipt == true)

    await store.send(.sessionDetail(.presented(.firstContentFrameRendered)))
    #expect(store.state.sessionDetail?.awaitsInitialViewReceipt == false)
    #expect(store.state.locallyViewedMilliseconds[target.id] == 5_000)
    #expect(await eventually { viewed.value == [target.id] && prefetched.value == ["root"] })
    await store.skipInFlightEffects(strict: false)
  }

  @Test func uncachedTapAdoptsCompletedPreflightSynchronouslyAndSkipsDuplicateTaskRefresh() async {
    let target = session("fast")
    let items: [OpenCodeTranscriptItem] = [.userText(id: "f1", text: "Fast")]
    let transcriptCalls = LockIsolated(0)
    let preflight = OpenCodeClient.PreflightTranscript {
      .init(result: .success(items), context: .inconclusive, pageCursor: nil, observedSession: nil)
    }
    // Let the preflight settle before the tap so sessionTapped adopts it synchronously.
    _ = await preflight.value()

    let initial = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [session("root"), target], activeSessionIDs: [])
    )
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.beginTranscript = { _, sessionID, _, _ in
        guard sessionID == target.id else { return nil }
        return preflight
      }
      $0.openCodeClient.transcript = { _, sessionID, _ in
        if sessionID == target.id { transcriptCalls.withValue { $0 += 1 } }
        return items
      }
      $0.openCodeClient.viewSession = { _, _, _ in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sessionTapped(target.id))
    await store.receive(\.selectedTranscriptResponse)
    await store.receive(\.sessionDetail.transcriptResponse)
    await store.receive(\.sessionDetail.acceptedTranscriptUpdated)

    #expect(store.state.sessionDetail?.initialTranscriptIsFresh == true)
    #expect(store.state.sessionDetail?.initialTranscriptRequestIsExternal == false)
    #expect(store.state.sessionDetail?.items == items)

    // SessionView.task arrives after synchronous adoption: must not fire a duplicate .open refresh.
    await store.send(.sessionDetail(.presented(.task)))
    #expect(store.state.sessionDetail?.refresh == nil)
    #expect(transcriptCalls.value == 0)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func uncachedTapAdoptsInFlightDrawerPressReadWithoutCancellingIt() async {
    let target = session("pressed")
    let items: [OpenCodeTranscriptItem] = [.userText(id: "p1", text: "Head start")]
    let gate = LockIsolated<AsyncStream<Void>.Continuation?>(nil)
    let beginCount = LockIsolated(0)
    let cancelled = LockIsolated(false)

    let initial = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [session("root"), target], activeSessionIDs: [])
    )
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.beginTranscript = { _, sessionID, _, _ in
        guard sessionID == target.id else { return nil }
        beginCount.withValue { $0 += 1 }
        return OpenCodeClient.PreflightTranscript {
          let (stream, continuation) = AsyncStream<Void>.makeStream()
          gate.setValue(continuation)
          await withTaskCancellationHandler {
            for await _ in stream { break }
          } onCancel: {
            cancelled.setValue(true)
            continuation.finish()
          }
          return .init(result: .success(items), context: .inconclusive, pageCursor: nil, observedSession: nil)
        }
      }
      $0.openCodeClient.transcript = { _, _, _ in items }
      $0.openCodeClient.viewSession = { _, _, _ in }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.drawerRowPressed(target.id))
    #expect(beginCount.value == 1)
    #expect(store.state.backgroundTranscriptReads[target.id]?.preflight != nil)

    // Tapping the same uncached row adopts the touch-down read instead of cancelling & restarting.
    await store.send(.sessionTapped(target.id))
    #expect(beginCount.value == 1, "Must reuse the in-flight drawerRowPressed read")
    #expect(!cancelled.value, "Adopting the read must not cancel its underlying HTTP task")
    #expect(await eventually { gate.value != nil })

    gate.withValue {
      $0?.yield()
      $0?.finish()
    }
    await store.receive(\.selectedTranscriptResponse)
    await store.receive(\.sessionDetail.transcriptResponse)
    await store.receive(\.sessionDetail.acceptedTranscriptUpdated)
    #expect(store.state.sessionDetail?.items == items)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func cachedTranscriptTouchReportsWhetherMetadataChanged() {
    var cache = CachedTranscriptSnapshots()
    let t0 = Date(timeIntervalSince1970: 1_000)
    let items: [OpenCodeTranscriptItem] = [.userText(id: "u1", text: "Hi")]
    cache.upsertEntries(
      for: server.persistenceID,
      with: [.init(serverID: server.persistenceID, sessionID: "root", updatedAt: t0, items: items, lastAccessedAt: t0)],
      now: t0
    )

    let unchanged = cache.touch(serverID: server.persistenceID, sessionID: "root", at: t0)
    #expect(!unchanged)
    let t1 = t0.addingTimeInterval(60)
    let changed = cache.touch(serverID: server.persistenceID, sessionID: "root", at: t1)
    #expect(changed)
    #expect(cache.entries.first?.lastAccessedAt == t1)
  }

  @Test func sessionTaskStartsOpenRefreshWithoutWaitingForDictationHoldRelease() async {
    let root = session("root")
    let (releaseStream, releaseContinuation) = AsyncStream<Void>.makeStream()
    let detail = SessionFeature.State(
      server: server,
      session: root,
      cachedItems: [.userText(id: "c1", text: "Cached")]
    )
    let store = TestStore(initialState: detail) { SessionFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.dictation.releaseHold = { _ in
        for await _ in releaseStream { break }
      }
      $0.openCodeClient.transcript = { _, _, _ in [.userText(id: "c1", text: "Cached")] }
      $0.openCodeClient.getSession = { _, _ in root }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.task)
    await store.receive(.refreshRequested(.open))
    #expect(store.state.nextRefreshID == 1)
    #expect(store.state.refresh == .init(id: 1, reason: .open))
    releaseContinuation.finish()
    await store.skipInFlightEffects(strict: false)
  }

  @Test func isTranscriptLoadingAvoidsObservingRefreshWhenCachedItemsExist() {
    var detail = SessionFeature.State(
      server: server,
      session: session("root"),
      cachedItems: [.userText(id: "c1", text: "Cached")]
    )
    var invalidated = false
    withObservationTracking {
      _ = detail.isTranscriptLoading
    } onChange: {
      MainActor.assumeIsolated { invalidated = true }
    }
    detail.nextRefreshID = 1
    detail.refresh = .init(id: 1, reason: .open)
    #expect(!invalidated, "Cached open refresh state must not invalidate views observing isTranscriptLoading")
  }

  @Test func liveEventsAndSnapshotChangesDropStaleUncachedBackgroundReadBeforeTap() async {
    var s1 = session("s1"), s2 = session("s2"), s3 = session("s3")
    s1.updatedAt = Date(timeIntervalSince1970: 90)
    s2.updatedAt = Date(timeIntervalSince1970: 80)
    s3.updatedAt = Date(timeIntervalSince1970: 70)
    let target = session("uncached")
    let staleItems: [OpenCodeTranscriptItem] = [.userText(id: "stale", text: "Stale")]
    let freshItems: [OpenCodeTranscriptItem] = [.userText(id: "fresh", text: "Fresh")]
    let beginCount = LockIsolated(0)
    let cancelledCount = LockIsolated(0)

    var initial = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [s1, s2, s3, target], activeSessionIDs: [])
    )
    initial.connectionStatus = .connected
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.beginTranscript = { _, sessionID, _, _ in
        guard sessionID == target.id else { return nil }
        let attempt = beginCount.withValue {
          $0 += 1
          return $0
        }
        return OpenCodeClient.PreflightTranscript {
          let (stream, continuation) = AsyncStream<Void>.makeStream()
          if attempt <= 2 {
            await withTaskCancellationHandler {
              for await _ in stream { break }
            } onCancel: {
              cancelledCount.withValue { $0 += 1 }
              continuation.finish()
            }
            return .init(result: .success(staleItems), context: .inconclusive, pageCursor: nil, observedSession: nil)
          }
          return .init(result: .success(freshItems), context: .inconclusive, pageCursor: nil, observedSession: nil)
        }
      }
      $0.openCodeClient.transcript = { _, _, _ in freshItems }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    // 1. Live SSE event invalidates an in-flight uncached touch-down read.
    await store.send(.drawerRowPressed(target.id))
    #expect(store.state.backgroundTranscriptReads[target.id]?.isFetching == true)
    await store.send(.serverEvent(.messageInvalidated(sessionID: target.id)))
    #expect(store.state.backgroundTranscriptReads[target.id] == nil)
    #expect(await eventually { cancelledCount.value == 1 })

    // 2. Snapshot refresh with updated timestamp invalidates a second uncached read
    // (s1/s2/s3 fill the 3-slot prefetch lookahead so target stays uncached).
    await store.send(.drawerRowPressed(target.id))
    #expect(store.state.backgroundTranscriptReads[target.id]?.isFetching == true)
    var updatedTarget = target
    updatedTarget.updatedAt = Date(timeIntervalSince1970: 50)
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: [s1, s2, s3, updatedTarget], activeSessionIDs: [])))
    #expect(store.state.backgroundTranscriptReads[target.id] == nil)
    #expect(await eventually { cancelledCount.value == 2 })

    // 3. Subsequent tap starts a fresh read instead of adopting stale pre-event items.
    await store.send(.sessionTapped(target.id))
    #expect(beginCount.value == 3)
    await store.receive(\.selectedTranscriptResponse)
    await store.receive(\.sessionDetail.transcriptResponse)
    await store.receive(\.sessionDetail.acceptedTranscriptUpdated)
    #expect(store.state.sessionDetail?.items == freshItems)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func draftFirstSendAndUnreadyCachedOpenHoldPrefetchUntilSettledAndRendered() async {
    let root = session("root"), neighbor = session("neighbor")
    let prefetched = LockIsolated<[String]>([])
    let rootRefreshGate = LockIsolated<AsyncStream<Void>.Continuation?>(nil)

    // 1. Draft promotion's Frame-1 callback must not fan out neighbor prefetches.
    var draftHome = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [root, neighbor], activeSessionIDs: [])
    )
    draftHome.connectionStatus = .connected
    draftHome.transcriptCache = [root.id: [.userText(id: "r1", text: "Root")]]
    draftHome.sessionDetail = draftHome.makeDraft()
    let created = session("created")
    draftHome.sessions.insert(created, at: 0)
    draftHome.sessionDetail?.session = created
    draftHome.sessionDetail?.draftBecameSessionID = created.id
    draftHome.sessionDetail?.initialTranscriptIsFresh = true
    draftHome.sessionDetail?.familyReadAt = Date(timeIntervalSince1970: 100)
    draftHome.sessionDetail?.pendingWorkPollSeconds = SessionFeature.State.settledPendingWorkSeconds

    let draftStore = TestStore(initialState: draftHome) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.dictation.prepare = {}
      $0.openCodeClient.transcript = { _, sessionID, _ in
        prefetched.withValue { $0.append(sessionID) }
        return [.userText(id: "p", text: "Prefetched")]
      }
      $0.openCodeClient.getSession = { _, _ in created }
      $0.openCodeClient.sessionFamily = { _, s in .init(sessions: [s], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    draftStore.exhaustivity = .off(showSkippedAssertions: false)
    await draftStore.send(.sessionDetail(.presented(.firstContentFrameRendered)))
    for _ in 0..<10 { await Task.yield() }
    #expect(prefetched.value.isEmpty, "Draft promotion's Frame-1 callback must not fan out neighbor prefetches")
    await draftStore.skipInFlightEffects(strict: false)

    // 2. A visible cached open holds neighbor prefetch both if `.open` refresh settles before Frame 1
    // and if Frame 1 arrives before `.open` refresh settles.
    var fastCachedHome = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [root, neighbor], activeSessionIDs: [])
    )
    fastCachedHome.connectionStatus = .connected
    fastCachedHome.transcriptCache = [root.id: [.userText(id: "r1", text: "Cached")]]
    fastCachedHome.sessionDetail = fastCachedHome.makeDetail(for: root, cachedItems: fastCachedHome.transcriptCache[root.id])
    fastCachedHome.sessionDetail?.isVisible = true

    let fastCachedStore = TestStore(initialState: fastCachedHome) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.dictation.prepare = {}
      $0.openCodeClient.transcript = { _, sessionID, _ in
        if sessionID != root.id { prefetched.withValue { $0.append(sessionID) } }
        return [.userText(id: "p", text: "Prefetched")]
      }
      $0.openCodeClient.getSession = { _, _ in root }
      $0.openCodeClient.sessionFamily = { _, s in .init(sessions: [s], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    fastCachedStore.exhaustivity = .off(showSkippedAssertions: false)
    await fastCachedStore.send(.sessionDetail(.presented(.refreshRequested(.open))))
    await fastCachedStore.receive(\.sessionDetail.refreshResponse)
    await fastCachedStore.receive(\.sessionDetail.acceptedTranscriptUpdated)
    #expect(prefetched.value.isEmpty, "Visible cached open must withhold neighbor prefetch until Frame 1")
    await fastCachedStore.send(.sessionDetail(.presented(.firstContentFrameRendered)))
    await fastCachedStore.receive(\.transcriptPrefetched)
    #expect(prefetched.value == [neighbor.id])
    await fastCachedStore.skipInFlightEffects(strict: false)
    prefetched.setValue([])

    // 3. Conversely, when Frame 1 arrives while `.open` refresh is still in flight, neighbor prefetch waits until `.open` refresh settles.
    var cachedHome = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [root, neighbor], activeSessionIDs: [])
    )
    cachedHome.connectionStatus = .connected
    cachedHome.transcriptCache = [root.id: [.userText(id: "r1", text: "Cached")]]
    cachedHome.sessionDetail = cachedHome.makeDetail(for: root, cachedItems: cachedHome.transcriptCache[root.id])
    cachedHome.sessionDetail?.isVisible = true

    let cachedStore = TestStore(initialState: cachedHome) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.dictation.prepare = {}
      $0.openCodeClient.transcript = { _, sessionID, _ in
        if sessionID == root.id {
          let (stream, continuation) = AsyncStream<Void>.makeStream()
          rootRefreshGate.setValue(continuation)
          for await _ in stream { break }
          return [.userText(id: "r1", text: "Settled")]
        }
        prefetched.withValue { $0.append(sessionID) }
        return [.userText(id: "p", text: "Prefetched")]
      }
      $0.openCodeClient.getSession = { _, _ in root }
      $0.openCodeClient.sessionFamily = { _, s in .init(sessions: [s], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    cachedStore.exhaustivity = .off(showSkippedAssertions: false)

    // Frame 1 renders before `.open` refresh settles (`initialTranscriptIsFresh == false`): no neighbor prefetch yet.
    await cachedStore.send(.sessionDetail(.presented(.firstContentFrameRendered)))
    #expect(await eventually { rootRefreshGate.value != nil })
    #expect(prefetched.value.isEmpty)

    // Release `.open` refresh: once it settles, neighbor prefetch runs.
    rootRefreshGate.withValue {
      $0?.yield()
      $0?.finish()
    }
    await cachedStore.receive(\.sessionDetail.refreshResponse)
    await cachedStore.receive(\.sessionDetail.acceptedTranscriptUpdated)
    await cachedStore.receive(\.transcriptPrefetched)
    #expect(prefetched.value == [neighbor.id])
    await cachedStore.skipInFlightEffects(strict: false)
  }

  @Test func retappingLoadingUncachedSessionStillSuppressesViewReceiptOnFailure() async {
    let target = OpenCodeSession(
      id: "retapped",
      title: "retapped",
      projectID: "project",
      directory: "/project",
      updatedAt: Date(timeIntervalSince1970: 10),
      idleMilliseconds: 5_000,
      viewedMilliseconds: 1_000
    )
    let viewed = LockIsolated<[String]>([])
    let gate = LockIsolated<AsyncStream<Void>.Continuation?>(nil)

    var initial = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [session("root"), target], activeSessionIDs: [])
    )
    initial.connectionStatus = .connected
    let store = TestStore(initialState: initial) { HomeFeature() } withDependencies: {
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.dictation.prepare = {}
      $0.openCodeClient.getSession = { _, _ in target }
      $0.openCodeClient.transcript = { _, sessionID, _ throws(OpenCodeClientError) in
        if sessionID == target.id {
          let (stream, continuation) = AsyncStream<Void>.makeStream()
          gate.setValue(continuation)
          for await _ in stream { break }
          throw OpenCodeClientError(message: "Couldn’t load session")
        }
        return []
      }
      $0.openCodeClient.viewSession = { _, sessionID, _ in
        viewed.withValue { $0.append(sessionID) }
      }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.sessionFamily = { _, s in .init(sessions: [s], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.sessionTapped(target.id))
    #expect(store.state.sessionDetail?.awaitsInitialViewReceipt == true)
    #expect(viewed.value.isEmpty)

    // Re-tapping the same row while initial GET /message is still in flight must not send POST /view.
    await store.send(.sessionTapped(target.id))
    #expect(store.state.sessionDetail?.awaitsInitialViewReceipt == true)
    #expect(viewed.value.isEmpty)
    #expect(await eventually { gate.value != nil })

    gate.withValue {
      $0?.yield()
      $0?.finish()
    }
    await store.receive(\.selectedTranscriptResponse)
    await store.receive(\.sessionDetail.transcriptResponse)
    #expect(store.state.sessionDetail?.awaitsInitialViewReceipt == true)

    await store.send(.sessionDetail(.presented(.visibilityChanged(true))))
    await store.send(.sessionDetail(.presented(.firstContentFrameRendered)))
    // Even after a subsequent list snapshot refresh while the failed detail sits visible on screen,
    // neither phone nor server marks the failed session read.
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: [session("root"), target], activeSessionIDs: [])))
    #expect(viewed.value.isEmpty, "A failed initial load must never acknowledge POST /view even after a re-tap")
    #expect(store.state.locallyViewedMilliseconds[target.id] == nil, "A failed initial load must leave local read state untouched across snapshot refreshes")
    #expect(store.state.sessions.first { $0.id == target.id }?.viewedMilliseconds == 1_000)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func resetForSessionChangeClearsVisitStateHeldSpaceTopGapLinkPreviewsAndJumpCallback() async throws {
    let linkLoadStarted = LockIsolated(false)
    let linkGate = LockIsolated<AsyncStream<Void>.Continuation?>(nil)
    let (controller, firstConfig, list, window) = try withDependencies {
      $0.linkPreviewClient.load = { _ in
        linkLoadStarted.setValue(true)
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        linkGate.setValue(continuation)
        for await _ in stream { break }
        return .loaded(.init(kind: .page, title: "Late Outgoing Title"))
      }
    } operation: {
      try makeTranscriptListHarness(id: "visit-a", count: 4, reduceMotion: false)
    }
    defer { window.isHidden = true }

    let bridge = SessionScrollEdgeBridge()
    controller.setShowsJumpButton = TranscriptListView.jumpButtonUpdater(for: controller, bridge: bridge)

    // Dirty per-visit state, held space, top gap, disclosures, reveals, and an in-flight link preview.
    let baseTopInset = list.contentInset.top
    controller.topGapBaseInset = baseTopInset
    list.contentInset.top = baseTopInset + 120
    controller.visit.topGapClosesAt = CACurrentMediaTime() + 5
    controller.trailingSpace = 64
    _ = controller.heldSpaceDrain.step(64, timestamp: 1, targetTimestamp: 1 + 1.0 / 60, pixel: 1)
    controller.writeBottomInset()
    controller.lastSeenHeight = 920
    controller.visit.revisedRows[.message("m0")] = CACurrentMediaTime()
    controller.visit.pendingLinkPreviewRepaints.insert(.message("m0"))
    controller.visit.catchUpLandsUntil = CACurrentMediaTime() + 5
    controller.visit.aboveScreenResize = 42
    controller.visit.aboveScreenResizeBase = 600
    controller.disclosure.toolGroups.insert("tools-1")
    _ = controller.agentReveal.arrive("m0", at: 10)
    let target = try #require(LinkPreviewTarget(URL(string: "https://github.com/acme/widget/pull/1240")!))
    #expect(target.loadsMetadata)
    controller.linkPreviews.appeared(target, row: "m0")
    #expect(await eventually { linkLoadStarted.value })

    // Queue a deferred jump-button update for the outgoing session right before switching.
    controller.setShowsJumpButton(true)

    var secondConfig = firstConfig
    secondConfig.sessionID = "visit-b"
    secondConfig.transcriptIdentity = .init(serverID: "srv", visit: 2, sessionID: "visit-b")
    controller.update(
      configuration: secondConfig,
      composerHeight: 80,
      top: .init(),
      reduceMotion: false,
      jumpRequest: 0
    )

    // Drain queued DispatchQueue.main.async blocks and finish the outgoing link-preview task.
    await Task.yield()
    await MainActor.run {}
    linkGate.withValue {
      $0?.yield()
      $0?.finish()
    }
    await Task.yield()
    await MainActor.run {}

    #expect(controller.trailingSpace == 0)
    #expect(list.contentInset.top == baseTopInset)
    #expect(abs(list.contentOffset.y - (-list.adjustedContentInset.top)) < 0.5)
    #expect(controller.lastSeenHeight == 0)
    #expect(controller.visit.topGapClosesAt == 0)
    #expect(controller.visit.revisedRows.isEmpty)
    #expect(controller.visit.pendingLinkPreviewRepaints.isEmpty)
    #expect(controller.visit.catchUpLandsUntil == 0)
    #expect(controller.visit.aboveScreenResize == 0)
    #expect(controller.visit.aboveScreenResizeBase == nil)
    #expect(controller.disclosure.toolGroups.isEmpty)
    #expect(controller.agentReveal.arrival(of: "m0") == nil)
    #expect(!bridge.showsJumpButton, "Outgoing session's queued jump-button callback must be dropped")
    #expect(controller.linkPreviews.preview(for: target).display == .pending, "Outgoing session's in-flight link preview must be dropped on reset")
  }

  @Test func composerCollaboratorResetsClearTransientStateWhenIdle() {
    let picker = OnePickerController()
    picker.handedKeyboardToComposer = true
    #expect(picker.simulation.phase == .closed)
    picker.reset()
    #expect(!picker.handedKeyboardToComposer, "OnePickerController.reset() must clear transient @ObservationIgnored state even when phase is .closed")

    let inlinePhotos = InlinePhotoSelection()
    var invalidated = false
    withObservationTracking {
      _ = inlinePhotos.items
    } onChange: {
      MainActor.assumeIsolated { invalidated = true }
    }
    inlinePhotos.reset()
    #expect(!invalidated, "Resetting an already-empty InlinePhotoSelection must not fire observation")
    inlinePhotos.items = [PhotosPickerItem(itemIdentifier: "asset-1")]
    inlinePhotos.reset()
    #expect(inlinePhotos.items.isEmpty)
  }
}
