import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// Focused unit tests for Resonance onboarding, pairing link tolerance, and naming preservation.
@MainActor
struct ResonanceOnboardingTests {
  @Test
  func pairingLinksTolerateTrailingSlashesAndHarmlessQueryParameters() {
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/code/")
        == .init(origin: "https://box.example", code: "code")
    )
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/code//")
        == .init(origin: "https://box.example", code: "code")
    )
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/Ab3_x-9Q?utm_source=slack&fbclid=123")
        == .init(origin: "https://box.example", code: "Ab3_x-9Q")
    )
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/Ab3_x-9Q/?ref=messages&si=abc&s=1&gclid=g&igsh=i")
        == .init(origin: "https://box.example", code: "Ab3_x-9Q")
    )
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/Ab3_x-9Q?UTM_CAMPAIGN=invite")
        == .init(origin: "https://box.example", code: "Ab3_x-9Q")
    )
    #expect(
      OpenCodePairingLink.decode("https://box.example/auth/connect/Ab3_x-9Q?")
        == .init(origin: "https://box.example", code: "Ab3_x-9Q")
    )
  }

  @Test(arguments: [
    "https://box.example/auth/connect///",
    "https://box.example/auth/connect/code/extra/",
    "https://box.example/auth/connect/code?extra=1",
    "https://box.example/auth/connect/code?utm_source=slack&foo=bar",
    "https://box.example/auth/connect/code?next=/",
    "https://box.example/auth/connect/code?redirect=https://evil.example",
    "https://box.example/auth/connect/code?password=secret",
    "https://box.example/auth/connect/code?token=secret",
    "https://box.example/auth/connect/code?username=admin",
    "https://box.example/auth/connect/code?utm_source=slack&token=secret",
    "https://box.example/auth/connect/code#frag",
  ])
  func pairingLinksRejectUnknownCredentialRedirectAndMalformedVariants(link: String) {
    #expect(OpenCodePairingLink.decode(link) == nil)
  }

  @Test
  func pairingLinkNameSanitizesBidiControlsWhitespaceAndCapsLength() throws {
    let dirty = "  \u{202E}Olive\u{0007}\n\t  Box\u{2066}X\u{2069}\u{200F}\u{061C}  "
    #expect(OpenCodePairingLink.sanitizeName(dirty) == "Olive BoxX")
    #expect(OpenCodePairingLink.sanitizeName("\u{202E}\u{0000}\n  ") == nil)

    let long = String(repeating: "a", count: 80)
    #expect(OpenCodePairingLink.sanitizeName(long)?.count == 64)

    let decoded = try #require(
      OpenCodePairingLink.decode(#"{"code":"abc","urls":["https://evil.example"],"name":"\u202eWork\n\tMac\u200f"}"#)
    )
    #expect(decoded.name == "Work Mac")
  }

  @Test
  func pendingPairingUsesLinkNameWhenNonEmptyWhileDisclosingOrigin() {
    let named = AppFeature.State.PendingPairing(
      id: UUID(98),
      link: OpenCodePairingLink(
        origin: "https://18272ed1b352d8aa.opentunnel.xyz",
        code: "Ab3_x-9Q",
        name: "Olive Box"
      ),
      replacedServerNames: []
    )
    // Title always displays the real host so link.name cannot spoof the headline.
    #expect(named.title == "Pair with 18272ed1b352d8aa.opentunnel.xyz?")
    #expect(named.message == "OpenCode will pair with 18272ed1b352d8aa.opentunnel.xyz (“Olive Box”) and switch to it.")

    // Multi-address confirmation also includes sanitized link.name while disclosing every host.
    let twoHost = AppFeature.State.PendingPairing(
      id: UUID(97),
      link: OpenCodePairingLink(
        origin: "http://100.64.0.3:4096",
        code: "Ab3_x-9Q",
        alternateOrigins: ["http://192.168.1.10:4096"],
        name: "\u{202E}Olive\n  Box"
      ),
      replacedServerNames: []
    )
    #expect(twoHost.title == "Pair with 100.64.0.3:4096?")
    #expect(twoHost.message == "OpenCode will try 100.64.0.3:4096 and 192.168.1.10:4096 for “Olive Box” and switch to the first that answers.")

    let threeHost = AppFeature.State.PendingPairing(
      id: UUID(96),
      link: OpenCodePairingLink(
        origin: "http://100.64.0.3:4096",
        code: "Ab3_x-9Q",
        alternateOrigins: ["http://192.168.1.10:4096", "https://box.example"],
        name: "Olive Box"
      ),
      replacedServerNames: []
    )
    #expect(threeHost.title == "Pair with 100.64.0.3:4096?")
    #expect(threeHost.message == "OpenCode will try 100.64.0.3:4096, 192.168.1.10:4096, and box.example for “Olive Box” and switch to the first that answers.")

    let dualScheme = AppFeature.State.PendingPairing(
      id: UUID(95),
      link: OpenCodePairingLink(
        origin: "http://box.example",
        code: "Ab3_x-9Q",
        alternateOrigins: ["https://box.example"],
        name: "Olive Box"
      ),
      replacedServerNames: []
    )
    #expect(dualScheme.title == "Pair with box.example?")
    #expect(dualScheme.message == "OpenCode will try box.example for “Olive Box” and switch to the first address that answers.")

    let blank = AppFeature.State.PendingPairing(
      id: UUID(99),
      link: OpenCodePairingLink(
        origin: "https://18272ed1b352d8aa.opentunnel.xyz",
        code: "Ab3_x-9Q",
        name: "   "
      ),
      replacedServerNames: []
    )
    #expect(blank.title == "Pair with 18272ed1b352d8aa.opentunnel.xyz?")
    #expect(blank.message == "OpenCode will pair with 18272ed1b352d8aa.opentunnel.xyz and switch to it.")

    let sameAsHost = AppFeature.State.PendingPairing(
      id: UUID(100),
      link: OpenCodePairingLink(
        origin: "https://box.example",
        code: "Ab3_x-9Q",
        name: "box.example"
      ),
      replacedServerNames: []
    )
    #expect(sameAsHost.title == "Pair with box.example?")
    #expect(sameAsHost.message == "OpenCode will pair with box.example and switch to it.")
  }

  @Test
  func aPairingLinkEnteredManuallyPreservesTypedServerName() async {
    let redeemedLink = LockIsolated<OpenCodePairingLink?>(nil)
    let expected = OpenCodePairingLink(
      origin: "https://18272ed1b352d8aa.opentunnel.xyz",
      code: "abc",
      name: "Olive Box"
    )
    let store = TestStore(initialState: AppFeature.State()) { AppFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.openCodeClient.redeemPairing = { link throws(OpenCodeClientError) in
        redeemedLink.setValue(link)
        throw OpenCodeClientError(message: "stop here")
      }
    }
    await store.send(.addServerTapped) {
      $0.isEditingServer = true
      $0.connection = .picking
    }
    await store.send(.binding(BindingAction<AppFeature.State>.allCasePaths.serverName.embed("  Olive Box "))) {
      $0.serverName = "  Olive Box "
    }
    await store.send(.binding(BindingAction<AppFeature.State>.allCasePaths.serverURL.embed("https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/abc"))) {
      $0.serverURL = "https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/abc"
    }
    await store.send(.connectButtonTapped) {
      $0.serverURL = ""
      $0.isEditingServer = false
      $0.connection = .pairing
      $0.connectionGeneration = 1
      $0.connectionAttempt = .init(id: 1, server: expected.server)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.connection = .failed(
        message: "stop here",
        context: .init(server: expected.server, phase: .pair, attempt: 1)
      )
    }
    #expect(redeemedLink.value == expected)
  }

  @Test
  func staleManualEntryDraftNameIsNotCarriedOntoPastedPairingLink() async {
    let redeemedLink = LockIsolated<OpenCodePairingLink?>(nil)
    let failedDraft = OpenCodeServer(url: "http://10.0.0.5:4096", username: "opencode", password: "", name: "Old Lab")
    let rawLink = "https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/abc"
    let expectedUnnamed = OpenCodePairingLink(origin: "https://18272ed1b352d8aa.opentunnel.xyz", code: "abc")

    var initial = AppFeature.State()
    initial.manualEntryDraft = failedDraft
    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.openCodeClient.redeemPairing = { link throws(OpenCodeClientError) in
        redeemedLink.setValue(link)
        throw OpenCodeClientError(message: "stop here")
      }
    }

    await store.send(.addServerTapped) {
      $0.isEditingServer = true
      $0.load(failedDraft)
      $0.connection = .picking
    }
    await store.send(.binding(BindingAction<AppFeature.State>.allCasePaths.serverURL.embed(rawLink))) {
      $0.serverURL = rawLink
    }
    await store.send(.connectButtonTapped) {
      $0.serverURL = ""
      $0.isEditingServer = false
      $0.manualEntryDraft = nil
      $0.connection = .pairing
      $0.connectionGeneration = 1
      $0.connectionAttempt = .init(id: 1, server: expectedUnnamed.server)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.connection = .failed(
        message: "stop here",
        context: .init(server: expectedUnnamed.server, phase: .pair, attempt: 1)
      )
    }
    #expect(redeemedLink.value?.name == nil, "Stale failed plain-address name must not leak onto pairing link")

    // Resonance manual sheet paste also clears a stale failed plain-address name visually.
    var resonanceState = AppFeature.State()
    resonanceState.manualEntryDraft = failedDraft
    resonanceState.load(failedDraft)
    resonanceState.resonance.isManualOpen = true
    let resonanceStore = TestStore(initialState: resonanceState) { AppFeature() }
    await resonanceStore.send(.resonance(.delegate(.pasteLink(rawLink)))) {
      $0.serverName = ""
      $0.serverURL = rawLink
    }
  }

  @Test(arguments: [404, 410])
  func resonanceTryAgainAfterNonRetryable4xxOpensScanner(statusCode: Int) async {
    let attempts = LockIsolated(0)
    let rawLink = "https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/dead_code"
    let link = OpenCodePairingLink(origin: "https://18272ed1b352d8aa.opentunnel.xyz", code: "dead_code")
    let clock = TestClock()
    var initial = AppFeature.State()
    initial.resonance.isShowing = true
    initial.resonance.isFirstRun = true

    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.haptics.play = { _ in }
      $0.pairingCamera.access = { .authorized }
      $0.openCodeClient.redeemPairing = { _ throws(OpenCodeClientError) in
        attempts.withValue { $0 += 1 }
        throw OpenCodeClientError(message: "Terminal \(statusCode)", statusCode: statusCode)
      }
    }

    await store.send(.resonance(.delegate(.scanned(rawLink)))) {
      $0.resonance.retryLink = link
      $0.connection = .pairing
      $0.connectionGeneration = 1
      $0.connectionAttempt = .init(id: 1, server: link.server)
    }
    await store.receive(\.resonance.pairingBegan) {
      $0.resonance.landing = .pairing(minimumMet: false, homeReady: false)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.resonance.retryLink = nil
      $0.connection = .failed(
        message: "Terminal \(statusCode)",
        context: .init(server: link.server, phase: .pair, attempt: 1)
      )
    }
    await store.receive(\.resonance.pairingEnded) {
      $0.resonance.landing = .none
    }

    await store.send(.resonance(.tryAgainTapped))
    await store.receive(.resonance(.delegate(.tryAgain)))
    await store.receive(\.resonance.scanTapped) {
      $0.resonance.camera = .authorized
    }
    await store.receive(.resonance(.delegate(.scan))) {
      $0.isScanningPairingCode = true
      $0.connection = .picking
    }
    #expect(attempts.value == 1)
    #expect(!AppFeature.isTerminalPairingStatus(408))
    #expect(!AppFeature.isTerminalPairingStatus(429))
    #expect(!AppFeature.isTerminalPairingStatus(503))
    #expect(!AppFeature.isTerminalPairingStatus(nil))
  }

  @Test
  func resonanceTryAgainAfter401OpensScannerInsteadOfReRedeemingSpentCode() async {
    let attempts = LockIsolated(0)
    let rawLink = "https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/used_code"
    let link = OpenCodePairingLink(origin: "https://18272ed1b352d8aa.opentunnel.xyz", code: "used_code")
    let clock = TestClock()
    var initial = AppFeature.State()
    initial.resonance.isShowing = true
    initial.resonance.isFirstRun = true

    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.haptics.play = { _ in }
      $0.pairingCamera.access = { .authorized }
      $0.openCodeClient.redeemPairing = { _ throws(OpenCodeClientError) in
        attempts.withValue { $0 += 1 }
        throw OpenCodeClientError(message: "Expired", statusCode: 401)
      }
    }

    await store.send(.resonance(.delegate(.scanned(rawLink)))) {
      $0.resonance.retryLink = link
      $0.connection = .pairing
      $0.connectionGeneration = 1
      $0.connectionAttempt = .init(id: 1, server: link.server)
    }
    await store.receive(\.resonance.pairingBegan) {
      $0.resonance.landing = .pairing(minimumMet: false, homeReady: false)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.resonance.retryLink = nil
      $0.connection = .failed(
        message: "Expired",
        context: .init(server: link.server, phase: .pair, attempt: 1)
      )
    }
    await store.receive(\.resonance.pairingEnded) {
      $0.resonance.landing = .none
    }

    await store.send(.resonance(.tryAgainTapped))
    await store.receive(.resonance(.delegate(.tryAgain)))
    await store.receive(\.resonance.scanTapped) {
      $0.resonance.camera = .authorized
    }
    await store.receive(.resonance(.delegate(.scan))) {
      $0.isScanningPairingCode = true
      $0.connection = .picking
    }
    #expect(attempts.value == 1, "Spent 401 pairing code must not be redeemed a second time")
  }

  @Test
  func resonanceTryAgainAfter401FailureContextDetailOpensScannerEvenWithRetryLinkSet() async {
    let link = OpenCodePairingLink(origin: "https://18272ed1b352d8aa.opentunnel.xyz", code: "used_code")
    let detail = ConnectionFailureDetail(
      url: URL(string: "https://18272ed1b352d8aa.opentunnel.xyz")!,
      error: OpenCodeClientError(message: "Expired", statusCode: 401)
    )
    var initial = AppFeature.State()
    initial.resonance.isShowing = true
    initial.resonance.retryLink = link
    initial.connection = .failed(
      message: "Expired",
      context: .init(server: link.server, phase: .pair, attempt: 1, details: [detail])
    )

    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.haptics.play = { _ in }
      $0.pairingCamera.access = { .authorized }
      $0.openCodeClient.redeemPairing = { _ throws(OpenCodeClientError) in
        Issue.record("Must not re-redeem a 401 pairing token")
        throw OpenCodeClientError(message: "unexpected")
      }
    }

    await store.send(.resonance(.tryAgainTapped))
    await store.receive(.resonance(.delegate(.tryAgain))) {
      $0.resonance.retryLink = nil
    }
    await store.receive(\.resonance.scanTapped) {
      $0.resonance.camera = .authorized
    }
    await store.receive(.resonance(.delegate(.scan))) {
      $0.isScanningPairingCode = true
      $0.connection = .picking
    }
  }

  @Test
  func resonanceTryAgainAfterTransientPairFailureRetriesRedemption() async {
    let attempts = LockIsolated(0)
    let rawLink = "https://18272ed1b352d8aa.opentunnel.xyz/auth/connect/fresh_code"
    let link = OpenCodePairingLink(origin: "https://18272ed1b352d8aa.opentunnel.xyz", code: "fresh_code")
    let clock = TestClock()
    var initial = AppFeature.State()
    initial.resonance.isShowing = true
    initial.resonance.isFirstRun = true

    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.haptics.play = { _ in }
      $0.openCodeClient.redeemPairing = { _ throws(OpenCodeClientError) in
        attempts.withValue { $0 += 1 }
        throw OpenCodeClientError(message: "Timed out")
      }
    }

    await store.send(.resonance(.delegate(.scanned(rawLink)))) {
      $0.resonance.retryLink = link
      $0.connection = .pairing
      $0.connectionGeneration = 1
      $0.connectionAttempt = .init(id: 1, server: link.server)
    }
    await store.receive(\.resonance.pairingBegan) {
      $0.resonance.landing = .pairing(minimumMet: false, homeReady: false)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.connection = .failed(
        message: "Timed out",
        context: .init(server: link.server, phase: .pair, attempt: 1)
      )
    }
    await store.receive(\.resonance.pairingEnded) {
      $0.resonance.landing = .none
    }

    await store.send(.resonance(.tryAgainTapped))
    await store.receive(.resonance(.delegate(.tryAgain))) {
      $0.connection = .pairing
      $0.connectionGeneration = 2
      $0.connectionAttempt = .init(id: 2, server: link.server)
    }
    await store.receive(\.resonance.pairingBegan) {
      $0.resonance.landing = .pairing(minimumMet: false, homeReady: false)
    }
    await store.receive(\.pairingRedeemed) {
      $0.connectionAttempt = nil
      $0.connection = .failed(
        message: "Timed out",
        context: .init(server: link.server, phase: .pair, attempt: 2)
      )
    }
    await store.receive(\.resonance.pairingEnded) {
      $0.resonance.landing = .none
    }
    #expect(attempts.value == 2)
  }

  @Test
  func deletingLastSavedServerClearsStaleFailureStateForResonance() async {
    let doomed = OpenCodeServer(url: "https://old.example.com", username: "opencode", password: "pw")
    var initial = AppFeature.State()
    initial.$savedServers.withLock { $0 = [doomed] }
    initial.$savedServer.withLock { $0 = doomed }
    initial.connection = .failed(
      message: "Couldn’t reach old.example.com",
      context: .init(server: doomed, phase: .connect, attempt: 1)
    )
    initial.pairingError = "Old pairing error"
    initial.pasteError = "Old paste error"
    initial.resonance.retryLink = OpenCodePairingLink(origin: doomed.url, code: "old")

    let store = TestStore(initialState: initial) { AppFeature() } withDependencies: {
      $0.shareInbox.removeTargets = { _ in }
      $0.appIconBadge.forget = { _ in }
      $0.sessionNotifications.forget = { _ in }
      $0.systemIntegration.removeServer = { _ in }
    }

    await store.send(.serverDeleted(doomed)) {
      $0.$savedServers.withLock { $0 = [] }
      $0.$savedServer.withLock { $0 = nil }
      $0.pairingError = nil
      $0.pasteError = nil
      $0.resonance.retryLink = nil
      $0.connection = .picking
    }
    #expect(store.state.errorMessage == nil)
    #expect(store.state.errorPhase == nil)
    #expect(store.state.showsResonance)
    #expect(store.state.resonanceScreen.page == .onboarding)
  }

  @Test
  func editingServerURLOrNameClearsResonanceManualProblem() async {
    var initial = AppFeature.State()
    initial.resonance.isManualOpen = true
    initial.resonance.manualProblem = resonanceLinkProblemMessage

    let store = TestStore(initialState: initial) { AppFeature() }
    await store.send(.binding(BindingAction<AppFeature.State>.allCasePaths.serverURL.embed("https://box.example"))) {
      $0.serverURL = "https://box.example"
      $0.resonance.manualProblem = nil
    }

    var second = AppFeature.State()
    second.resonance.isManualOpen = true
    second.resonance.manualProblem = resonanceLinkProblemMessage
    let nameStore = TestStore(initialState: second) { AppFeature() }
    await nameStore.send(.binding(BindingAction<AppFeature.State>.allCasePaths.serverName.embed("Olive"))) {
      $0.serverName = "Olive"
      $0.resonance.manualProblem = nil
    }
  }

  @Test
  func resonanceRefreshesCameraPermissionOnForegroundReturn() async {
    let status = LockIsolated<CameraAccess>(.denied)
    let store = TestStore(initialState: ResonanceFeature.State()) { ResonanceFeature() } withDependencies: {
      $0.pairingCamera.access = { status.value }
    }
    // Before the scanner has asked, foregrounding is a no-op.
    await store.send(.sceneBecameActive)

    await store.send(.scanTapped) {
      $0.camera = .denied
    }
    await store.receive(.delegate(.scan))

    // User enables camera in iOS Settings and returns to the app.
    status.setValue(.authorized)
    await store.send(.sceneBecameActive) {
      $0.camera = .authorized
    }
    // Unchanged foreground return makes no state mutation.
    await store.send(.sceneBecameActive)
  }
}
