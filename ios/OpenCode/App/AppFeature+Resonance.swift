import ComposableArchitecture
import Foundation

/// The first run's Resonance onboarding over the real pairing flow: its
/// requests run the same scan, paste, manual entry and deep link pairing as
/// the rest of the app, and while its view is on screen the flow's progress
/// is mirrored into it (`ResonanceFeature.Landing`) so Pairing and Connected
/// keep their beats. Nothing here runs while the onboarding isn't showing.
extension AppFeature {
  var resonanceRequests: some Reducer<State, Action> {
    Reduce { state, action in
      if case .resonance(.appeared) = action, state.savedServers.isEmpty {
        // It leads until this pairing lands, though the server is saved before its sessions load.
        state.resonance.isFirstRun = true
      }
      guard case let .resonance(.delegate(request)) = action else { return .none }
      switch request {
      case .scan:
        state.pasteError = nil
        let opening = beginScanningPairingCode(&state)
        return .merge(opening, cancelConnection(&state))

      case .cancelScan:
        state.isScanningPairingCode = false
        return cancelConnection(&state)

      case let .scanned(text):
        return pair(withCode: text, tap: false, &state)

      case .openManual:
        // The form's fields as Add Server fills them (the last failed entry, or blank), without the full form.
        beginNewServer(&state)
        state.isEditingServer = false
        state.resonance.retryArrival = nil
        return cancelConnection(&state)

      case let .pasteLink(text):
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if OpenCodePairingLink.decode(trimmed) != nil || OpenCodePairingLink.isPairingEndpoint(trimmed),
           state.manualPairingName == nil {
          state.serverName = ""
        }
        state.serverURL = text
        return .none

      case .connect:
        let typed = state.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if OpenCodePairingLink.decode(typed) != nil {
          // Only a name newly entered in this form session names the paired computer.
          let name = state.manualPairingName
          state.resonance.isManualOpen = false
          state.serverURL = ""
          return pair(withCode: typed, tap: true, naming: name, &state)
        }
        if OpenCodePairingLink.isPairingEndpoint(typed) {
          state.resonance.isManualOpen = false
          return .send(.connectButtonTapped)
        }
        guard Self.isServerAddress(typed) else {
          haptics.play(.error)
          state.resonance.manualProblem = resonanceLinkProblemMessage
          return .none
        }
        // An address: if it fails, the full form opens with what was typed (`mirrorResonance`).
        haptics.play(.tap)
        state.resonance.isManualOpen = false
        state.resonance.manualAttempt = true
        return .send(.connectButtonTapped)

      case .cancelPairing:
        state.resonance.manualAttempt = false
        state.resonance.retryLink = nil
        state.resonance.retryArrival = nil
        // The sessions may have loaded inside Pairing's minimum beat; Cancel still wins.
        state.home = nil
        return .merge(cancelConnection(&state), .send(.resonance(.pairingEnded)))

      case .tryAgain:
        if state.pairingError != nil {
          state.pairingError = nil
          return .none
        }
        switch state.errorPhase {
        case .pair:
          let terminalFailure = state.errorContext?.details.contains {
            Self.isTerminalPairingStatus($0.statusCode)
          } == true
          guard !terminalFailure, let link = state.resonance.retryLink else {
            state.resonance.retryLink = nil
            state.resonance.retryArrival = nil
            return .send(.resonance(.scanTapped))
          }
          return redeem(link, &state)
        case .connect, .loadSessions:
          return selectServer(state.server, &state, pairing: state.resonance.retryArrival)
        case nil:
          return .none
        }

      case .backToOnboarding:
        state.pairingError = nil
        state.resonance.manualAttempt = false
        state.resonance.retryLink = nil
        state.resonance.retryArrival = nil
        return cancelConnection(&state)
      }
    }
  }

  func watchingResonance<Base: Reducer<State, Action>>(_ base: Base) -> Reduce<State, Action> {
    Reduce { state, action in
      let old = state.resonanceFlow
      let effect = base._reduce(into: &state, action: action)
      guard old != state.resonanceFlow else { return effect }
      return .merge(effect, mirrorResonance(from: old, &state))
    }
  }

  /// Mirrors the pairing flow into the onboarding while it shows: a pairing
  /// or connection starting, failing or being cancelled, and the computer's
  /// sessions loading under it.
  func mirrorResonance(from old: State.ResonanceFlow?, _ state: inout State) -> Effect<Action> {
    guard let old, let new = state.resonanceFlow, old != new else { return .none }
    if new.hasHome, !old.hasHome, let server = state.home?.server {
      state.resonance.manualAttempt = false
      return .send(.resonance(.homeLanded(name: server.friendlyName)))
    }
    if new.isInProgress, !old.isInProgress {
      return state.resonance.landing == .none ? .send(.resonance(.pairingBegan)) : .none
    }
    if old.isInProgress, !new.isInProgress, !new.hasHome {
      if new.isFailed, state.resonance.manualAttempt {
        // The sheet's address didn't connect: the full form, with its values and the error.
        state.resonance.manualAttempt = false
        state.isEditingServer = true
      }
      return .send(.resonance(.pairingEnded))
    }
    return .none
  }

  /// HTTP 4xx pairing failures other than transient 408 (timeout) and 429
  /// (rate limit) cannot succeed by re-redeeming the same token.
  static func isTerminalPairingStatus(_ statusCode: Int?) -> Bool {
    guard let statusCode, (400..<500).contains(statusCode) else { return false }
    return statusCode != 408 && statusCode != 429
  }

  /// Text that can be tried as a server's address: one token, with or
  /// without a scheme, naming a host.
  static func isServerAddress(_ text: String) -> Bool {
    guard !text.isEmpty, !text.contains(where: \.isWhitespace),
          let components = URLComponents(string: withDefaultScheme(text)),
          ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
          let host = components.host, !host.isEmpty
    else { return false }
    return true
  }
}

extension AppFeature.State {
  /// The onboarding leads the app: no server yet, or this launch's first
  /// pairing is still on its way in (its Pairing and Connected beats).
  var showsResonance: Bool {
    resonance.landing != .none || (home == nil && (savedServers.isEmpty || resonance.isFirstRun))
  }

  /// What the pairing flow is doing, as the onboarding mirrors it; nil while it isn't showing.
  nonisolated struct ResonanceFlow: Equatable, Sendable {
    var isInProgress: Bool
    var isFailed: Bool
    var hasHome: Bool
  }

  var resonanceFlow: ResonanceFlow? {
    guard resonance.isShowing else { return nil }
    let inProgress = switch connection {
    case .pairing, .connecting, .loadingHome: true
    default: false
    }
    return ResonanceFlow(isInProgress: inProgress, isFailed: errorMessage != nil, hasHome: home != nil)
  }

  /// What the onboarding shows, from the real flow.
  var resonanceScreen: ResonanceScreen {
    var screen = ResonanceScreen()
    screen.mode = resonance.mode
    screen.camera = resonance.camera
    screen.isLocked = resonance.lockedCode != nil
    screen.isManualOpen = resonance.isManualOpen
    screen.linkPasted = resonance.linkPasted
    screen.manualProblem = resonance.manualProblem
    screen.scanProblem = pasteError
    let typed = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    // Always tappable, as in the design: an empty or wrong link says why in the hint.
    screen.isConnectEnabled = connectionProgressLabel == nil
    if let link = OpenCodePairingLink.decode(typed) {
      screen.namePrompt = link.name ?? link.server.friendlyName
    } else {
      screen.namePrompt = typed.isEmpty ? "Name" : credentialNamePrompt
    }
    if let pending = pendingPairing {
      screen.deepLink = .init(id: pending.id, title: pending.title, message: pending.message)
    }
    switch resonance.landing {
    case .connected:
      screen.page = .connected
      screen.computerName = home?.server.friendlyName
      screen.host = home?.server.host
      return screen
    case .pairing(_, homeReady: true):
      screen.page = .pairing(.loadingSessions)
      screen.host = home?.server.host
      return screen
    default:
      break
    }
    switch connection {
    case .pairing:
      screen.page = .pairing(.redeeming)
      screen.host = connectionAttempt?.server.host
    case .connecting:
      screen.page = .pairing(.connecting)
      screen.host = connectionAttempt?.server.host
    case let .loadingHome(server):
      screen.page = .pairing(.loadingSessions)
      screen.host = server.host
    case let .failed(message, _, _):
      screen.page = .failure
      screen.failureMessage = message
      screen.canCopyErrorReport = true
      screen.failureTitle = failureTitle(defaultPhase: .pair)
    default:
      if let pairingError {
        screen.page = .failure
        screen.failureTitle = "Couldn’t Pair"
        screen.failureMessage = pairingError
      } else if isScanningPairingCode {
        screen.page = .scan
      }
    }
    return screen
  }

  var connectFailureTitle: String { failureTitle(defaultPhase: .connect) }

  func failureTitle(defaultPhase: AppFeature.FailureContext.Phase) -> String {
    switch errorPhase ?? defaultPhase {
    case .pair: "Couldn’t Pair"
    case .connect: "Couldn’t Connect to \(errorContext?.friendlyName ?? "Server")"
    case .loadSessions: "Couldn’t Load Sessions"
    }
  }
}
