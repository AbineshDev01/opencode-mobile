import ComposableArchitecture
import Foundation

/// Where a pairing lands once its computer's sessions load (t485): the
/// install's first computer opens a ready session, another new computer
/// opens the drawer on its sessions, and re-pairing a known one stays put.
/// Every pairing that lands plays the handshake: `.success` and, for
/// VoiceOver, the computer's name.
extension AppFeature {
  nonisolated enum PairingArrival: Equatable, Sendable {
    /// This install's first computer ever: a new session in its latest project.
    case firstComputer
    /// A computer no saved server is or shares an address with.
    case newComputer
    case knownComputer

    init(_ server: OpenCodeServer, among saved: [OpenCodeServer], history: InstallHistory) {
      if saved.isEmpty, history != .paired {
        self = .firstComputer
      } else {
        self = server.isNewComputer(among: saved) ? .newComputer : .knownComputer
      }
    }
  }

  /// The pairing's Home just loaded. Anything the person asked for on the
  /// way in (`asked`: a share, notification or system action) wins over
  /// where the pairing would take them; the handshake plays either way.
  func landPairing(_ arrival: PairingArrival?, server: OpenCodeServer, asked: Bool, handshake: Bool = true) -> Effect<Action> {
    guard let arrival else { return .none }
    @Dependency(\.accessibilityAnnouncer) var accessibilityAnnouncer
    if handshake {
      haptics.play(.success)
      accessibilityAnnouncer.announce("Connected to \(server.friendlyName)", false)
    }
    guard !asked else { return .none }
    switch arrival {
    case .firstComputer: return .send(.home(.firstComputerPaired))
    case .newComputer: return .send(.home(.pairedComputerOpened))
    case .knownComputer: return .none
    }
  }

  /// A scanned or pasted code: leave Home and redeem it, or say why it can't
  /// pair. `tap` answers the press (Paste, Connect); the onboarding's camera
  /// lock has already answered with its own haptic. `naming` replaces the
  /// link's own name for the computer.
  func pair(withCode text: String, tap: Bool, naming name: String? = nil, _ state: inout State) -> Effect<Action> {
    LaunchBloomController.completeColdLaunch()
    state.pasteError = nil
    state.pendingPairing = nil
    state.ignoredPendingPairingCount = 0
    state.pairingError = nil
    state.isScanningPairingCode = false
    state.isEditingServer = false
    state.editingSavedServer = nil
    state.manualEntryDraft = nil
    leaveHome(&state)
    switch validatePairing(text) {
    case var .success(link):
      // The code was read; `.success` waits for the pairing to land.
      if tap { haptics.play(.tap) }
      if let name { link.name = name }
      return redeem(link, &state)
    case let .failure(error):
      haptics.play(.error)
      // Try Again after a code that isn't one opens the scanner, not the last link.
      state.resonance.retryLink = nil
      state.resonance.retryArrival = nil
      return cancelConnection(&state, connection: .failed(message: error.message, phase: .pair))
    }
  }

  /// A pasted or scanned code, as a target to redeem, or as the reason it
  /// isn't one.
  func validatePairing(_ text: String) -> Result<OpenCodePairingLink, OpenCodeClientError> {
    guard let link = OpenCodePairingLink.decode(text) else {
      return .failure(OpenCodeClientError(message: invalidPairingCodeMessage))
    }
    // `opencode pair` reports whatever the service is bound to. If that's
    // only loopback, no amount of retrying will help — say so precisely.
    guard !link.isLoopback else {
      return .failure(OpenCodeClientError(message: loopbackPairingMessage))
    }
    return .success(link.normalizedForRedemption)
  }

  /// What a failed pairing says beside Paste: a code that isn't a pairing
  /// link at all reads as one, not as the long "run opencode pair" hint.
  func pairingProblem(for message: String) -> String {
    message == invalidPairingCodeMessage ? notAPairingLinkMessage : message
  }

  /// An unsolicited pairing link (`onOpenURL`, transcript tap, or in-app
  /// browser tap) waits for confirmation; one arriving while another waits
  /// is ignored.
  func requestPairing(_ text: String, _ state: inout State) -> Effect<Action> {
    LaunchBloomController.completeColdLaunch()
    if let pending = state.pendingPairing {
      state.ignoredPendingPairingCount += 1
      let count = state.ignoredPendingPairingCount
      AppLog.app.info("pairing link ignored while pending id=\(pending.id.uuidString) ignoredCount=\(count)")
      return .none
    }
    switch validatePairing(text) {
    case let .success(link):
      state.pairingError = nil
      state.ignoredPendingPairingCount = 0
      state.pendingPairing = .init(
        id: uuid(),
        link: link,
        replacedServerNames: link.replacedServers(in: state.knownServers).map(\.displayName)
      )
      return .none
    case let .failure(error):
      haptics.play(.error)
      state.pairingError = error.message
      return .none
    }
  }

  /// The person confirmed the waiting link: leave Home and redeem it.
  func beginPairing(_ link: OpenCodePairingLink, _ state: inout State) -> Effect<Action> {
    state.pendingPairing = nil
    state.ignoredPendingPairingCount = 0
    state.pairingError = nil
    state.isScanningPairingCode = false
    state.isEditingServer = false
    state.editingSavedServer = nil
    state.manualEntryDraft = nil
    leaveHome(&state)
    haptics.play(.tap)
    return redeem(link, &state)
  }

  /// Returns from a failed pairing or server-picker screen to the server that
  /// was open before leaving Home. If connecting to `returnServer` already
  /// failed (for example, an offline remote tunnel), reopens its cached Home
  /// offline instead of trapping the person in a failed reconnect loop.
  func returnToPreviousServer(_ state: inout State) -> Effect<Action> {
    guard let server = state.returnServer else { return .none }
    if state.errorPhase == .connect || state.errorPhase == .loadSessions,
       state.errorContext?.serverPersistenceID == server.persistenceID {
      return restoreHomeOffline(for: server, &state)
    }
    return selectServer(server, &state)
  }

  /// Reopens `server`'s Home from local cache without requiring a live probe,
  /// matching cold-launch restore so a pairing failure never traps the person
  /// outside their cached sessions and Settings.
  func restoreHomeOffline(for server: OpenCodeServer, _ state: inout State) -> Effect<Action> {
    let rejected = state.errorContext?.details.contains {
      $0.statusCode == HomeFeature.State.credentialsRejectedStatus
    } == true
    let errorMessage = state.errorMessage
    let entry = state.savedServers.first { $0.persistenceID == server.persistenceID } ?? server
    let cancellation = cancelConnection(&state, connection: .connected)
    state.isScanningPairingCode = false
    state.isEditingServer = false
    state.editingSavedServer = nil
    state.returnServer = nil
    if state.savedServer != entry {
      state.$savedServer.withLock { $0 = entry }
    }
    state.restoreCachedHome(for: entry, status: .disconnected, now: homeSnapshotDate.now)
    state.home?.credentialsRejected = rejected
    state.home?.connectionErrorMessage = errorMessage
    return cancellation
  }

  /// Exchange a one-time pairing link for a token, then connect normally.
  func redeem(_ link: OpenCodePairingLink, _ state: inout State) -> Effect<Action> {
    let link = link.normalizedForRedemption
    if state.resonance.isShowing {
      state.resonance.retryLink = link
      state.resonance.retryArrival = nil
      state.resonance.manualAttempt = false
    }
    state.pendingNotification = nil
    state.connection = .pairing
    state.diagnosis = nil
    state.isDiagnosingConnection = false
    state.connectionGeneration += 1
    let attempt = ConnectionAttempt(
      id: state.connectionGeneration,
      server: link.server
    )
    state.connectionAttempt = attempt
    return .merge(
      .cancel(id: CancelID.diagnosis),
      .run { send in
        do throws(OpenCodeClientError) {
          let server = try await openCodeClient.redeemPairing(link)
          await send(.pairingRedeemed(attemptID: attempt.id, .success(server)))
        } catch {
          await send(.pairingRedeemed(attemptID: attempt.id, .failure(error)))
        }
      }
      .cancellable(id: CancelID.health, cancelInFlight: true)
    )
  }
}

extension AppFeature.State {
  /// An unsolicited pairing link (`onOpenURL`, transcript tap, or in-app
  /// browser tap) waiting for explicit confirmation before redeeming,
  /// navigating, or replacing a saved server's credentials.
  nonisolated struct PendingPairing: Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var link: OpenCodePairingLink
    var replacedServerNames: [String] = []

    init(
      id: UUID = UUID(),
      link: OpenCodePairingLink,
      replacedServerNames: [String] = []
    ) {
      self.id = id
      self.link = link
      self.replacedServerNames = replacedServerNames
    }

    var host: String { link.server.host }

    /// The link's sanitized explicit name when non-empty; nil otherwise.
    var name: String? {
      OpenCodePairingLink.sanitizeName(link.name)
    }

    /// Distinct display hosts across `link.redeemOrigins`, preserving order.
    var hosts: [String] {
      var seen: Set<String> = []
      return link.redeemOrigins
        .map { OpenCodeServer(url: $0, username: "opencode", password: "").host }
        .filter { seen.insert($0.lowercased()).inserted }
    }

    /// Always names the real host so an attacker-controlled `link.name` cannot
    /// spoof the confirmation headline.
    var title: String {
      "Pair with \(host)?"
    }

    var message: String {
      let allHosts = hosts
      let labelSuffix = name.map { " for “\($0)”" } ?? ""
      let action: String
      switch allHosts.count {
      case 0, 1:
        if link.redeemOrigins.count > 1 {
          action = "OpenCode will try \(host)\(name != host ? labelSuffix : "") and switch to the first address that answers."
        } else if let name, name != host {
          action = "OpenCode will pair with \(host) (“\(name)”) and switch to it."
        } else {
          action = "OpenCode will pair with \(host) and switch to it."
        }
      case 2:
        action = "OpenCode will try \(allHosts[0]) and \(allHosts[1])\(labelSuffix) and switch to the first that answers."
      default:
        let leading = allHosts.dropLast().joined(separator: ", ")
        action = "OpenCode will try \(leading), and \(allHosts[allHosts.count - 1])\(labelSuffix) and switch to the first that answers."
      }
      guard !replacedServerNames.isEmpty else { return action }
      let names = replacedServerNames.joined(separator: ", ")
      return "\(action) Saved credentials for \(names) may be replaced."
    }
  }
}

let invalidPairingCodeMessage = "That isn’t an OpenCode pairing code. Open Settings › Pairing in OpenCode Desktop or run opencode pair --remote, then scan the QR code or paste the link."
let loopbackPairingMessage = "That server only listens on localhost, so this \(ThisDevice.casualName) can’t reach it. Open Settings › Pairing in OpenCode Desktop or run opencode pair --remote to connect from any network."
