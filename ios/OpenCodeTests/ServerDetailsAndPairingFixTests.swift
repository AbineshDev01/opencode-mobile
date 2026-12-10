import ComposableArchitecture
import Foundation
import Sharing
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// Regression coverage for OC-380 Worker 3:
/// - Bug A: Settings › Server Details layout compression / overflow on iPhone & iPad
/// - Bug B: `DrawerListController` `UIFocusSystem` crash during `reloadData` on iPad
/// - Bug C: Pairing error copy (Desktop + CLI) and pairing-failure escape hatches
@MainActor
@Suite(.serialized)
struct ServerDetailsAndPairingFixTests {
  // MARK: - Bug A: Server Details Layout

  @Test func adaptiveTilePairUsesTwoEqualColumnsWhenWideAndStacksWhenNarrowOrLargeType() {
    let normal = AdaptiveTilePair(spacing: 12, minColumnWidth: 156, stacksVertically: false)
    #expect(!normal.usesTwoColumns(for: 288), "Narrow 320 pt Slide Over window stacks into one column")
    #expect(normal.usesTwoColumns(for: 343), "375 pt iPhone portrait fits two equal columns")
    #expect(normal.usesTwoColumns(for: 361), "393 pt iPhone portrait fits two equal columns")
    #expect(normal.usesTwoColumns(for: 428), "460 pt iPad Stage Manager window fits two equal columns")
    #expect(normal.usesTwoColumns(for: 900), "Wide iPad window uses two equal columns")

    let accessibility = AdaptiveTilePair(spacing: 12, minColumnWidth: 156, stacksVertically: true)
    #expect(!accessibility.usesTwoColumns(for: 428), "Large Dynamic Type stacks vertically")
  }

  @Test func serverDetailsTilesAndProblemBannerNeverOverflowOrStarveAccountsCard() throws {
    let accountsWidth = LockIsolated<CGFloat>(0)
    let skillsWidth = LockIsolated<CGFloat>(0)
    let bannerWidth = LockIsolated<CGFloat>(0)

    let failedMCP = OpenCodeMCPServer(
      name: "corporate-gateway",
      status: .failed(
        "https://toqanflow.example.com/mcp-server/http does not cover https://n8n.example.com/mcp/v1/stream?token=very-long-parameter"
      )
    )
    let skills = [
      OpenCodeAutocompleteSkill(id: "s1", name: "accessibility-dynamic-type-specialist", description: nil),
      OpenCodeAutocompleteSkill(id: "s2", name: "accessibility-sufficient-contrast-specialist", description: nil),
    ]

    struct Harness: View {
      let containerWidth: CGFloat
      let stacksVertically: Bool
      let failedMCP: OpenCodeMCPServer
      let skills: [OpenCodeAutocompleteSkill]
      let onBannerWidth: (CGFloat) -> Void
      let onAccountsWidth: (CGFloat) -> Void
      let onSkillsWidth: (CGFloat) -> Void

      var body: some View {
        VStack(spacing: 12) {
          ProblemBanner(mcp: failedMCP, action: {})
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onBannerWidth($0) }
          AdaptiveTilePair(stacksVertically: stacksVertically) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Accounts").lineLimit(1)
              Text("5").font(.largeTitle.bold())
            }
            .padding(18)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onAccountsWidth($0) }

            VStack(alignment: .leading, spacing: 8) {
              Text("Skills").lineLimit(1)
              TrailingFadeClip {
                VStack(alignment: .leading, spacing: 1) {
                  ForEach(skills) { skill in
                    Text(skill.name).lineLimit(1)
                  }
                }
                .font(.caption.monospaced())
              }
            }
            .padding(18)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { onSkillsWidth($0) }
          }
        }
        .frame(width: containerWidth)
      }
    }

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 460, height: 500)
    defer {
      window.rootViewController = nil
      window.isHidden = true
    }

    // 1. 428 pt content width (460 pt narrow iPad window from ANztGfepP0i32e0fwIJrVjI):
    // Accounts and Skills receive identical column widths; ProblemBanner stays at 428 pt.
    let wideHost = UIHostingController(
      rootView: Harness(
        containerWidth: 428,
        stacksVertically: false,
        failedMCP: failedMCP,
        skills: skills,
        onBannerWidth: { bannerWidth.setValue($0) },
        onAccountsWidth: { accountsWidth.setValue($0) },
        onSkillsWidth: { skillsWidth.setValue($0) }
      )
    )
    window.rootViewController = wideHost
    window.makeKeyAndVisible()
    wideHost.view.setNeedsLayout()
    wideHost.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    wideHost.view.layoutIfNeeded()
    #expect(abs(bannerWidth.value - 428) <= 1, "ProblemBanner stays bounded to 428 pt (got \(bannerWidth.value))")
    #expect(abs(accountsWidth.value - 208) <= 1, "Accounts card gets half the row (got \(accountsWidth.value))")
    #expect(abs(skillsWidth.value - 208) <= 1, "Skills card gets half the row (got \(skillsWidth.value))")

    // 2. 288 pt content width (320 pt Slide Over window): both cards stack to full 288 pt width.
    let narrowHost = UIHostingController(
      rootView: Harness(
        containerWidth: 288,
        stacksVertically: false,
        failedMCP: failedMCP,
        skills: skills,
        onBannerWidth: { bannerWidth.setValue($0) },
        onAccountsWidth: { accountsWidth.setValue($0) },
        onSkillsWidth: { skillsWidth.setValue($0) }
      )
    )
    window.rootViewController = narrowHost
    narrowHost.view.setNeedsLayout()
    narrowHost.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    narrowHost.view.layoutIfNeeded()
    #expect(abs(bannerWidth.value - 288) <= 1)
    #expect(abs(accountsWidth.value - 288) <= 1, "Narrow window stacks Accounts to full width")
    #expect(abs(skillsWidth.value - 288) <= 1, "Narrow window stacks Skills to full width")
  }

  // MARK: - Bug B: DrawerListController Focus-Update Guard

  private func makeDrawerHome(
    server: OpenCodeServer,
    sessionIDs: [String]
  ) -> HomeFeature.State {
    let sessions = sessionIDs.enumerated().map { idx, id in
      OpenCodeSession(
        id: id,
        title: "Session \(id)",
        projectID: "proj",
        directory: "/project",
        updatedAt: Date(timeIntervalSince1970: TimeInterval(100 + idx))
      )
    }
    return withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(
        server: server,
        snapshot: .init(projects: [], sessions: sessions, activeSessionIDs: [])
      )
    }
  }

  private func makeDrawerList(_ state: HomeFeature.State, serverSwap: ServerSwapTarget? = nil) -> DrawerListController {
    let inputs = DrawerListInputs(
      selectedSessionID: nil,
      reducedMotion: false,
      increasedContrast: false,
      isDrawerVisible: true,
      customBottom: false,
      hardBottomEdge: false,
      topGap: 0,
      bottomGap: 0,
      style: DrawerListStyle(),
      serverSwap: serverSwap
    )
    let controller = DrawerListController(
      store: Store(initialState: state) { HomeFeature() },
      pinDrag: DrawerPinDrag(),
      timeReveal: DrawerTimeReveal(),
      headerScroll: DrawerHeaderScrollState(),
      shortcutMotion: DrawerShortcutMotion(),
      serverSwap: ServerSwapMotion(),
      inputs: inputs,
      actions: DrawerListActions(select: { _ in }, menu: { _, _ in UIMenu(children: []) }, openCatchUp: {}, openWhatsNew: {})
    )
    controller.loadViewIfNeeded()
    return controller
  }

  @Test func drawerListDefersSnapshotFlushAndReloadDuringUIFocusUpdate() async throws {
    let server = OpenCodeServer(url: "http://localhost:9", username: "opencode", password: "")
    let state = makeDrawerHome(server: server, sessionIDs: ["s1", "s2"])
    defer { state.$pinnedSessionKeys.withLock { $0.removeAll() } }

    let controller = makeDrawerList(state)
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
    controller.view.frame = container.bounds
    container.addSubview(controller.view)
    controller.view.layoutIfNeeded()
    #expect(controller.builds == 1)
    #expect(!controller.items.contains(.header(.pinned)))

    let collectionView = try #require(controller.collectionView as? DrawerListCollectionView)
    collectionView.enterFocusUpdate()
    #expect(controller.isUpdatingFocus)

    // Mutating observed state and calling reloadData/flush mid-focus-update must defer
    // rather than synchronously tearing down focused cells (UIFocusSystem.m:812).
    state.$pinnedSessionKeys.withLock { $0 = ["\(server.persistenceID)|s1"] }
    collectionView.reloadData()
    controller.flush()
    controller.view.layoutIfNeeded()
    #expect(controller.builds == 1, "Snapshot build/apply is deferred while UIFocusSystem is updating focus")
    #expect(!controller.items.contains(.header(.pinned)))

    // Next main-queue turn settles the focus update and flushes the pending snapshot cleanly.
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
    #expect(!controller.isUpdatingFocus)
    #expect(controller.builds == 2)
    #expect(controller.items.contains(.header(.pinned)))
    #expect(controller.items.contains(.session("s1")))
  }

  @Test func drawerListServerSwapAppliesSnapshotsWithoutReloadDataCrash() async throws {
    let serverA = OpenCodeServer(url: "http://10.0.0.1:4096", username: "opencode", password: "a")
    let serverB = OpenCodeServer(url: "http://10.0.0.2:4096", username: "opencode", password: "b")
    let state = makeDrawerHome(server: serverA, sessionIDs: ["a1", "a2"])

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 360, height: 640)
    let controller = makeDrawerList(state)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer {
      window.rootViewController = nil
      window.isHidden = true
    }
    controller.view.layoutIfNeeded()
    #expect(controller.items.contains(.session("a1")))

    // Connecting swap shows ghost rows cleanly.
    let connectingInputs = DrawerListInputs(
      selectedSessionID: nil, reducedMotion: false, increasedContrast: false,
      isDrawerVisible: true, customBottom: false, hardBottomEdge: false, topGap: 0, bottomGap: 0,
      style: DrawerListStyle(),
      serverSwap: ServerSwapTarget(id: serverB.persistenceID, name: "Server B", order: 1, isConnecting: true)
    )
    controller.update(inputs: connectingInputs, safeArea: .zero)
    controller.view.layoutIfNeeded()
    #expect(controller.items.contains(.ghost(0)))

    // Returning from ghost rows cross-dissolves via diffable apply + layoutIfNeeded.
    let settledInputs = DrawerListInputs(
      selectedSessionID: nil, reducedMotion: false, increasedContrast: false,
      isDrawerVisible: true, customBottom: false, hardBottomEdge: false, topGap: 0, bottomGap: 0,
      style: DrawerListStyle(),
      serverSwap: ServerSwapTarget(id: serverA.persistenceID, name: "Server A", order: 0, isConnecting: false)
    )
    controller.update(inputs: settledInputs, safeArea: .zero)
    controller.view.layoutIfNeeded()
    #expect(controller.items.contains(.session("a1")))
    #expect(!controller.items.contains(.ghost(0)))
  }

  // MARK: - Bug C: Pairing Error Copy & Escape Hatches

  @Test func pairingErrorCopyMentionsDesktopAndCLIWithCurlyApostrophes() {
    #expect(invalidPairingCodeMessage.contains("That isn’t an OpenCode pairing code."))
    #expect(invalidPairingCodeMessage.contains("Settings › Pairing"))
    #expect(invalidPairingCodeMessage.contains("opencode pair --remote"))
    #expect(!invalidPairingCodeMessage.contains("'"))
    #expect(!invalidPairingCodeMessage.contains("`"))

    #expect(loopbackPairingMessage.contains("only listens on localhost"))
    #expect(loopbackPairingMessage.contains("Settings › Pairing"))
    #expect(loopbackPairingMessage.contains("opencode pair --remote"))
    #expect(!loopbackPairingMessage.contains("'"))
    #expect(!loopbackPairingMessage.contains("`"))

    let expired = OpenCodeClient.pairingFailure([
      OpenCodeClientError(message: "Unauthorized", statusCode: 401),
    ])
    #expect(expired.statusCode == 401)
    #expect(expired.message.hasPrefix("Couldn’t pair"))
    #expect(expired.message.contains("expired"))
    #expect(expired.message.contains("Settings › Pairing"))
    #expect(expired.message.contains("opencode pair --remote"))
    #expect(!expired.message.contains("'"))
    #expect(!expired.message.contains("`"))

    let unsupported = OpenCodeClient.pairingFailure([
      OpenCodeClientError(message: "Not Found", statusCode: 404),
    ])
    #expect(unsupported.statusCode == 404)
    #expect(unsupported.message.hasPrefix("Couldn’t pair"))
    #expect(unsupported.message.contains("OpenCode Desktop or CLI"))
    #expect(!unsupported.message.contains("'"))
  }

  @Test func pairingFailureEscapeHatchRestoresOfflineHomeWhenReturnServerIsUnreachable() async throws {
    let tunnel = OpenCodeServer(
      url: "https://3383b70c52f321fe.r7anizd3zqwm.opentunnel.xyz",
      username: "opencode",
      password: "1790000000.token",
      alternateURLs: ["http://192.168.1.50:4096"]
    )
    let lanWinner = tunnel.at(url: "http://192.168.1.50:4096")
    let other = OpenCodeServer(
      url: "https://other.opentunnel.xyz",
      username: "opencode",
      password: "token"
    )
    let cachedSession = OpenCodeSession(
      id: "ses_1",
      title: "Cached work",
      projectID: "proj",
      directory: "/work",
      updatedAt: Date(timeIntervalSince1970: 50)
    )
    let snapshot = OpenCodeHomeSnapshot(projects: [], sessions: [cachedSession], activeSessionIDs: [])
    let memory = InMemoryStorage()
    let now = Date(timeIntervalSince1970: 100)

    let initialState = withDependencies {
      $0.defaultInMemoryStorage = memory
      $0.defaultFileStorage = .inMemory
      $0.homeSnapshotDate.now = now
    } operation: {
      var initial = AppFeature.State()
      initial.$savedServer.withLock { $0 = other }
      initial.$savedServers.withLock { $0 = [tunnel] }
      initial.$cachedHomeSnapshots.withLock {
        $0[tunnel.persistenceID] = CachedHomeSnapshot(
          serverID: tunnel.persistenceID,
          snapshot: snapshot,
          capturedAt: Date(timeIntervalSince1970: 90)
        )
      }
      initial.returnServer = tunnel
      initial.home = nil
      // Pairing failed on another server: Back must attempt a live connection to returnServer first.
      initial.connection = .failed(
        message: "Couldn’t pair",
        phase: .pair,
        context: .init(server: other, phase: .pair, attempt: 1)
      )
      return initial
    }

    let store = TestStore(initialState: initialState) {
      AppFeature()
    } withDependencies: {
      $0.defaultInMemoryStorage = memory
      $0.defaultFileStorage = .inMemory
      $0.homeSnapshotDate.now = now
      $0.serverLink.probe = { _ in lanWinner }
      $0.openCodeClient.homeSnapshot = { _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Couldn’t load sessions", statusCode: 502)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    // 1. Tapping Back after another server's failure tries connecting live to returnServer;
    //    even when an alternate LAN URL wins probe before homeSnapshot fails (.loadSessions),
    //    FailureContext tracks serverPersistenceID so the next Back escapes cleanly.
    await store.send(.returnToServerTapped) {
      $0.connection = .connecting
    }
    await store.receive(\.healthResponse)
    await store.receive(\.homeResponse) {
      $0.connectionAttempt = nil
      $0.connection = .failed(
        message: "Couldn’t load sessions",
        context: .init(server: lanWinner, phase: .loadSessions, attempt: 1)
      )
    }

    // 2. Tapping Back again restores cached Home offline using savedServers' canonical primary URL.
    await store.send(.returnToServerTapped)
    #expect(store.state.returnServer == nil, "Escaping a failed returnServer clears the loop")
    #expect(store.state.savedServer == tunnel, "Canonical primary URL order from savedServers is preserved")
    #expect(store.state.connection == .connected)
    #expect(store.state.home?.server == tunnel)
    #expect(store.state.home?.connectionStatus == .disconnected)
    #expect(store.state.home?.connectionErrorMessage == "Couldn’t load sessions")
    #expect(store.state.home?.credentialsRejected == false)
    #expect(store.state.home?.sessions.map(\.id) == ["ses_1"])

    // 3. HTTP 401 on returnServer (.connect) preserves credentialsRejected on the restored offline Home.
    let unauthorizedURL = try #require(URL(string: tunnel.url))
    let unauthorized = OpenCodeClientError(
      message: "Invalid password",
      statusCode: 401,
      connectionFailures: [ConnectionFailureDetail(url: unauthorizedURL, error: OpenCodeClientError(message: "Invalid password", statusCode: 401))]
    )
    let authStore = TestStore(initialState: {
      var s = store.state
      s.home = nil
      s.returnServer = tunnel
      s.connection = .failed(
        message: unauthorized.message,
        context: .init(server: tunnel, phase: .connect, attempt: 2, details: unauthorized.connectionFailures)
      )
      return s
    }()) {
      AppFeature()
    } withDependencies: {
      $0.defaultInMemoryStorage = memory
      $0.defaultFileStorage = .inMemory
      $0.homeSnapshotDate.now = now
    }
    authStore.exhaustivity = .off(showSkippedAssertions: false)
    await authStore.send(.returnToServerTapped)
    #expect(authStore.state.home?.connectionStatus == .disconnected)
    #expect(authStore.state.home?.credentialsRejected == true)
    #expect(authStore.state.home?.connectionErrorMessage == "Invalid password")
    await store.finish()
    await authStore.finish()
  }

#if !APP_STORE
  @Test func onboardingPairingFailuresAlwaysDismissCleanly() async {
    let dismissals = LockIsolated(0)
    let clock = TestClock()
    let onboarding = TestStore(
      initialState: OnboardingPlaygroundFeature.State(phase: .failed, failedWith: .wrongCode, controlsHidden: true)
    ) {
      OnboardingPlaygroundFeature()
    } withDependencies: {
      $0.continuousClock = clock
      $0.dismiss = DismissEffect { dismissals.withValue { $0 += 1 } }
    }

    await onboarding.send(.backTapped) { $0.phase = .camera }
    await onboarding.send(.controlTapped(.fail)) {
      $0.phase = .failed
      $0.failedWith = .unreachable
    }
    await onboarding.send(.closeTapped)
    #expect(dismissals.value == 1)
  }
#endif
}
