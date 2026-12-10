import ComposableArchitecture
import CoreGraphics
import Darwin
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// Guards the 1,008 KB iOS device main-thread stack budget across:
/// - Bug A: `WindowAppFeature` → `AppFeature` → `HomeFeature` → `SessionFeature`
///   (`caretChanged` inside a hosted `SessionView` and `sceneWillEnterForeground` /
///   `returnedToApp`, plus 1 MB `pthread` reducer metadata decoding).
/// - Bug B: `TranscriptHostingCell.preferredLayoutAttributesFitting` with hundreds
///   of inline math runs (`InlineMath.text`) and session chips (`SessionChipText.text`),
///   plus re-entrancy protection.
/// - Bug C: `Date` boundary comparisons avoiding `@backDeployed(before: iOS 27.2)`
///   `Date.>=` / `Date.<=` thunks.
@MainActor
@Suite(.serialized)
struct MainThreadStackBudgetTests {
  /// iPhones allocate 1,008 KB for Thread 0 (`16fcbc000-16fdb8000 [1008K]`).
  /// Even in unoptimized Debug builds, full live `Store.send` + SwiftUI
  /// observation must leave generous headroom.
  static let debugStoreSendBudget = 512 * 1024
  static let debugTranscriptMeasureBudget = 512 * 1024

  @Test func windowAppStoreSendCaretChangedAndReturnedToAppFitDeviceStackBudget() throws {
    let awayStart = Date(timeIntervalSince1970: 50_000)
    let now = LockIsolated(awayStart)
    let memory = InMemoryStorage()
    let server = OpenCodeServer(url: "https://stack-budget.example", username: "opencode", password: "")
    let project = OpenCodeProject(id: "proj_1", name: "Project", directory: "/project")
    let openSession = OpenCodeSession(
      id: "ses_open",
      title: "Open Session",
      projectID: project.id,
      directory: project.directory,
      updatedAt: awayStart
    )
    let otherSession = OpenCodeSession(
      id: "ses_other",
      title: "Other Session",
      projectID: project.id,
      directory: project.directory,
      updatedAt: awayStart.addingTimeInterval(-60)
    )

    let appState = withDependencies {
      $0.defaultInMemoryStorage = memory
      $0.defaultFileStorage = .inMemory
    } operation: {
      var home = HomeFeature.State(
        server: server,
        snapshot: .init(projects: [project], sessions: [openSession, otherSession], activeSessionIDs: [])
      )
      home.$openAtLaunchChoices.withLock { $0 = [server.persistenceID: .newSession] }
      home.$lastViewedSessionIDs.withLock { $0 = [server.persistenceID: openSession.id] }
      home.$appLeftAt.withLock { $0 = nil }
      home.$sessionReadDates.withLock { $0 = [:] }
      home.$sessionSeenWatermarks.withLock { $0 = SessionSeenWatermarks() }
      home.restoreInitialSession()
      home.sessionDetail?.autocomplete.loadedCatalogDirectoryKey = project.directory
      home.sessionDetail?.autocomplete.skills = [
        OpenCodeAutocompleteSkill(id: "kit-motion", name: "kit-motion", description: "Motion"),
      ]
      home.sessionDetail?.autocomplete.loadedCommandsDirectoryKey = project.directory

      var initial = AppFeature.State()
      initial.$savedServer.withLock { $0 = server }
      initial.$savedServers.withLock { $0 = [server] }
      initial.home = home
      return initial
    }

    let store = Store(initialState: appState) {
      WindowAppFeature()
    } withDependencies: {
      $0.defaultInMemoryStorage = memory
      $0.defaultFileStorage = .inMemory
      $0.appAwayDate = DateGenerator { now.value }
      $0.date = .constant(awayStart)
      $0.continuousClock = TestClock()
      $0.serverLink.streamSilence = { _ in nil }
      $0.openCodeClient.events = { _ in AsyncThrowingStream { $0.finish() } }
      $0.openCodeClient.homeSnapshot = { _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "offline")
      }
      $0.dictation.prepare = {}
      $0.dictation.releaseHold = { _ in }
      $0.openCodeClient.getSession = { _, _ in openSession }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: [], defaultModel: nil) }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.mentionSessions = { _, _, _ in [] }
      $0.openCodeClient.skills = { _, _ in [] }
      $0.openCodeClient.agents = { _, _ in [] }
      $0.openCodeClient.findFiles = { _, _, _, _ in [] }
      $0.openCodeClient.commands = { _, _ in [] }
    }

    let homeStore: StoreOf<HomeFeature> = try #require(store.scope(\.home, action: \.home))
    let sessionStore: StoreOf<SessionFeature> = try #require(
      homeStore.scope(\.sessionDetail, action: \.sessionDetail.presented)
    )

    // Mount a live SessionView so PerceptionRegistrar / SwiftUI .onChange(of: store.autocomplete)
    // runs synchronously during Store.send, matching TestFlight crash ACmVPYDUroiO2_-rWMb7BRU.
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let host = UIHostingController(rootView: SessionView(store: sessionStore))
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    defer {
      window.rootViewController = nil
      window.isHidden = true
      window.windowScene = nil
    }

    let caretClosedBytes = StackHighWater.measure {
      _ = sessionStore.send(.autocomplete(.caretChanged(0)))
    }
    #expect(
      caretClosedBytes < Self.debugStoreSendBudget,
      "caretChanged (closed) used \(caretClosedBytes / 1024) KB of stack (budget \(Self.debugStoreSendBudget / 1024) KB)"
    )

    // Opening autocomplete via Store.send defers currentFrame publish off the active
    // reducer stack and flushes cleanly on the main runloop.
    let caretOpenBytes = StackHighWater.measure {
      _ = sessionStore.send(.autocomplete(.textEdited("@", caret: .moved(1))))
    }
    #expect(sessionStore.autocomplete.isOpen)
    #expect(
      caretOpenBytes < Self.debugStoreSendBudget,
      "textEdited opening autocomplete used \(caretOpenBytes / 1024) KB of stack (budget \(Self.debugStoreSendBudget / 1024) KB)"
    )
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    // Exercise returnedToApp via sceneWillEnterForeground after a long absence,
    // matching TestFlight crash ABVS_hix2aB-oFDq1wVDVWk.
    _ = homeStore.send(.sceneEnteredBackground)
    now.setValue(awayStart.addingTimeInterval(HomeFeature.newSessionAfterAway + 5))
    let returnedBytes = StackHighWater.measure {
      var still = Transaction()
      still.disablesAnimations = true
      withTransaction(still) {
        _ = homeStore.send(.sceneWillEnterForeground)
      }
    }
    #expect(store.home?.sessionDetail?.isDraft == true)
    #expect(
      returnedBytes < Self.debugStoreSendBudget,
      "sceneWillEnterForeground (returnedToApp) used \(returnedBytes / 1024) KB of stack (budget \(Self.debugStoreSendBudget / 1024) KB)"
    )
    print(
      "[StackBudget] caretClosed=\(caretClosedBytes)B caretOpen=\(caretOpenBytes)B returnedToApp=\(returnedBytes)B budget=\(Self.debugStoreSendBudget)B"
    )
  }

  @Test func autocompleteMotionControllerCoalescesDeferredFramePublishOffReducerStack() {
    let controller = AutocompleteMotionController()
    let invalidations = LockIsolated(0)
    withObservationTracking {
      _ = controller.currentFrame
    } onChange: {
      invalidations.withValue { $0 += 1 }
    }

    // Syncing an unchanged closed state never invalidates currentFrame observers.
    controller.sync(
      state: ComposerAutocompleteState(caretUTF16Offset: 3),
      composerWidth: 360,
      composerHeight: 56,
      displayScale: 3,
      reducedMotion: false,
      deferFramePublish: true
    )
    #expect(invalidations.value == 0)

    // Opening with deferFramePublish defers the @Observable currentFrame mutation
    // until the main runloop block runs after the caller unwinds.
    let openState = ComposerAutocompleteState(
      activeTrigger: AutocompleteTrigger(mode: .mention, query: "", key: "at:0", utf16Start: 0, utf16End: 1),
      caretUTF16Offset: 1,
      rows: [.skill(.init(id: "s1", name: "skill-one", description: nil))],
      selectedRowID: "skill:s1"
    )
    #expect(openState.isOpen)
    controller.sync(
      state: openState,
      composerWidth: 360,
      composerHeight: 56,
      displayScale: 3,
      reducedMotion: false,
      deferFramePublish: true
    )
    #expect(invalidations.value == 0, "Deferred sync must not mutate @Observable currentFrame synchronously on the caller's stack")
    #expect(!controller.currentFrame.isOpen)

    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    #expect(invalidations.value == 1)
    #expect(controller.currentFrame.isOpen)
    controller.reset()
  }

  /// Spawns a real OS-enforced 1 MB pthread (`pthread_attr_setstacksize(&attr, 1024 * 1024)`)
  /// and verifies that decoding the collapsed `WindowAppFeature` / `AppFeature` /
  /// `HomeFeature` / `SessionFeature` reducer body types and building balanced
  /// `SessionChipText` trees stay well within 128 KB of stack.
  /// (Live `@MainActor` `Store.send` + `UIHostingController` run on Thread 0 under
  /// `StackHighWater` above because Swift 6 isolated `Reducer` conformances assert
  /// `dispatch_assert_queue(main)` at runtime.)
  @Test func collapsedReducerMetadataAndBalancedTextBuildOnRealOneMegabytePthread() {
    let oneMegabyte = 1024 * 1024
    let probe = Self.runOneMegabytePthreadProbe(windowAppType: WindowAppFeature<AppFeature>.self)
    #expect(probe.spawnSucceeded)
    #expect(probe.stackSize >= oneMegabyte && probe.stackSize <= oneMegabyte + 64 * 1024)
    #expect(
      probe.stackUsedBytes > 0 && probe.stackUsedBytes < 128 * 1024,
      "1 MB pthread metadata + balanced Text used \(probe.stackUsedBytes / 1024) KB of stack (budget 128 KB)"
    )
    #expect(probe.homeBodyType.contains("HomeFeature"))
    #expect(probe.sessionBodyType.contains("SessionFeature"))
    #expect(!probe.homeBodyType.contains("_OnChangeReducer<ComposableArchitecture._OnChangeReducer"))
    #expect(!probe.sessionBodyType.contains("_OnChangeReducer<ComposableArchitecture._OnChangeReducer"))
    #expect(probe.builtChipText)
    print("[StackBudget] pthread1MB stackSize=\(probe.stackSize)B used=\(probe.stackUsedBytes)B")
  }

  /// Regression test for Crash `AOjnhm6tqX_wXeHABFT4eYQ` (`TranscriptLayoutProbe.swift`):
  /// hundreds of inline math runs (`InlineMath.text`) and session chips (`SessionChipText.text`)
  /// must compose via `Text.concatenated` (`O(log N)` depth) rather than linear
  /// `Text("\(a)\(b)")` nesting (`O(N)` `LocalizedStringKey.resolve` recursion),
  /// and `TranscriptHostingCell.preferredLayoutAttributesFitting` must guard re-entrancy.
  @Test func inlineMathAndSessionChipsMeasureInHostingCellWithinDeviceStackBudget() throws {
    let mathMarkdown = (0..<260).map { "$x_{\($0)}$" }.joined(separator: " ")
    let mathBlock = try #require(OpenCodeMarkdownBlock.blocks(from: mathMarkdown, inlineCache: nil).first)
    guard case let .paragraph(mathAttributed) = mathBlock.kind else {
      Issue.record("Expected paragraph with inline math runs")
      return
    }
    #expect(InlineMath.contains(mathAttributed))

    let sessionIDs = (0..<260).map { index in
      String(format: "ses_%026d", index)
    }
    let chipMarkdown = sessionIDs.joined(separator: " ")
    let chipBlock = try #require(OpenCodeMarkdownBlock.blocks(from: chipMarkdown, inlineCache: nil).first)
    guard case let .paragraph(chipParagraph) = chipBlock.kind else {
      Issue.record("Expected paragraph with session links")
      return
    }
    let chipPresented = try #require(SessionLinkText.present(chipParagraph, targets: [:]))
    let chipText = try #require(SessionChipText.text(chipPresented.text) { Text($0) })

    let cell = TranscriptHostingCell(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
    cell.contentConfiguration = UIHostingConfiguration {
      VStack(alignment: .leading, spacing: 8) {
        InlineMath.text(mathAttributed, fontSize: 17)
        chipText
      }
      .frame(width: 358, alignment: .leading)
    }

    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = CGRect(x: 0, y: 0, width: 390, height: 200)

    var fittedSize: CGSize = .zero
    let usedBytes = StackHighWater.measure {
      fittedSize = cell.preferredLayoutAttributesFitting(attributes).frame.size
    }
    #expect(fittedSize.height > 40)
    #expect(
      usedBytes < Self.debugTranscriptMeasureBudget,
      "Measuring 260 inline math runs + 260 session chips used \(usedBytes / 1024) KB of stack (budget \(Self.debugTranscriptMeasureBudget / 1024) KB)"
    )
    print("[StackBudget] transcriptCellMeasure=\(usedBytes)B budget=\(Self.debugTranscriptMeasureBudget)B")

    // Re-entrancy guard: if fittedHeight re-enters preferredLayoutAttributesFitting on
    // the same cell, it returns immediately without infinite recursion.
    var reentered = false
    cell.fittedHeight = { [weak cell] measured, frame in
      if !reentered, let cell {
        reentered = true
        let nested = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        nested.frame = frame
        _ = cell.preferredLayoutAttributesFitting(nested)
      }
      return measured
    }
    let guarded = cell.preferredLayoutAttributesFitting(attributes)
    #expect(reentered)
    #expect(guarded.frame.height > 40)
  }

  /// Regression test for Crash `AL3dj7hHmWtzZYoDSciYwzk` (`Date.>=` / `Date.<=`
  /// `@backDeployed(before: iOS 27.2)` thunk jumping to `0x0`): boundary comparisons
  /// using `!(a < b)` / `!(b < a)` preserve exact `<=` and `>=` semantics.
  @Test func dateBoundaryComparisonsPreserveExactSemanticsWithoutBackDeployedThunks() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let equal = Date(timeIntervalSince1970: 1_000)
    let earlier = Date(timeIntervalSince1970: 990)
    let later = Date(timeIntervalSince1970: 1_010)

    #expect(HomeFeature.lastKnownActivityDeadline(capturedAt: nil, now: t0) == nil)
    #expect(HomeFeature.lastKnownActivityDeadline(capturedAt: later, now: t0) == nil, "Future capture is rejected")
    #expect(
      HomeFeature.lastKnownActivityDeadline(capturedAt: equal, now: t0)
        == t0.addingTimeInterval(HomeFeature.lastKnownActivityLifetime),
      "Exact equal capture timestamp is accepted"
    )
    #expect(
      HomeFeature.lastKnownActivityDeadline(capturedAt: earlier, now: t0)
        == earlier.addingTimeInterval(HomeFeature.lastKnownActivityLifetime)
    )

    let pA = OpenCodeProject(id: "a", name: "A", directory: "/a")
    let pB = OpenCodeProject(id: "b", name: "B", directory: "/b")
    let sessions = [
      OpenCodeSession(id: "s1", title: "1", projectID: "a", directory: "/a", updatedAt: t0),
      OpenCodeSession(id: "s2", title: "2", projectID: "a", directory: "/a", updatedAt: earlier),
      OpenCodeSession(id: "s3", title: "3", projectID: "b", directory: "/b", updatedAt: later),
    ]
    let server = OpenCodeServer(url: "https://date-hygiene.example", username: "", password: "")
    let home = withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(server: server, snapshot: .init(projects: [pA, pB], sessions: sessions, activeSessionIDs: []))
    }
    let recency: [OpenCodeProject] = [pA, pB].byRecency(of: sessions)
    #expect(home.projectsByRecency.map(\.id) == ["b", "a"])
    #expect(recency.map(\.id) == ["b", "a"])
  }

  nonisolated private final class PthreadProbeResult: @unchecked Sendable {
    let windowAppType: Any.Type
    var spawnSucceeded = false
    var stackSize = 0
    var stackUsedBytes = 0
    var homeBodyType = ""
    var sessionBodyType = ""
    var builtChipText = false

    init(windowAppType: Any.Type) {
      self.windowAppType = windowAppType
    }
  }

  nonisolated private static func runOneMegabytePthreadProbe(windowAppType: Any.Type) -> PthreadProbeResult {
    let oneMegabyte = 1024 * 1024
    let box = PthreadProbeResult(windowAppType: windowAppType)
    var attr = pthread_attr_t()
    guard pthread_attr_init(&attr) == 0 else { return box }
    defer { pthread_attr_destroy(&attr) }
    guard pthread_attr_setstacksize(&attr, oneMegabyte) == 0 else { return box }

    let raw = Unmanaged.passRetained(box).toOpaque()
    var thread: pthread_t?
    let rc = pthread_create(
      &thread,
      &attr,
      { arg -> UnsafeMutableRawPointer? in
        let selfThread = pthread_self()
        let result = Unmanaged<PthreadProbeResult>.fromOpaque(arg).takeRetainedValue()
        result.spawnSucceeded = true
        result.stackSize = pthread_get_stacksize_np(selfThread)
        result.stackUsedBytes = StackHighWater.measure {
          _ = String(reflecting: result.windowAppType)
          _ = String(reflecting: AppFeature.Body.self)
          result.homeBodyType = String(reflecting: HomeFeature.Body.self)
          result.sessionBodyType = String(reflecting: SessionFeature.Body.self)

          let parts = (0..<500).map { Text(verbatim: "part-\($0) ") }
          let joined = Text.concatenated(parts)
          result.builtChipText = String(describing: joined).isEmpty == false
        }
        return nil
      },
      raw
    )
    if rc == 0, let thread {
      _ = pthread_join(thread, nil)
    } else {
      Unmanaged<PthreadProbeResult>.fromOpaque(raw).release()
    }
    return box
  }
}


