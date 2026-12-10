import ComposableArchitecture
import Foundation
import UIKit

/// The first run's Resonance onboarding: pair with your computer by scanning
/// its code, pasting its link or adding it by hand, over the Resonance field.
/// It holds only what the onboarding itself owns (the Desktop/CLI choice, the
/// camera's answer, a found code's lock, the sheet, the landing's beats);
/// every pairing and connection runs through `AppFeature`'s real flow
/// (`AppFeature+Resonance.swift`), whose state the view reads as
/// `AppFeature.State.resonanceScreen`. `AppFeature` mirrors its flow into
/// this state only while the view is on screen (`isShowing`).
@Reducer
struct ResonanceFeature {
  @ObservableState
  struct State: Equatable {
    /// The onboarding appeared with no saved server: it leads until its first
    /// pairing lands and the connected beat has shown over the app.
    var isFirstRun = false
    /// The view is on screen.
    var isShowing = false
    var mode = Mode.desktop
    /// The camera, once the scanner asked; nil before.
    var camera: CameraAccess?
    /// A code the camera found, held while the viewfinder tightens.
    var lockedCode: String?
    /// The Add Server sheet.
    var isManualOpen = false
    /// The sheet's Paste just filled the link.
    var linkPasted = false
    /// Why the sheet's link can't connect, shown in its hint.
    var manualProblem: String?
    /// The connection in flight is the sheet's address: if it fails, the
    /// full server form opens with what was typed.
    var manualAttempt = false
    /// The link the last pairing redeemed, for Try Again.
    var retryLink: OpenCodePairingLink?
    /// How the last redeemed pairing arrives, so Try Again after a failed
    /// connection still lands it as the first (or a new) computer.
    var retryArrival: AppFeature.PairingArrival?
    var landing = Landing.none
    /// The computer the landing is for, named in the connected announcement.
    var landedName: String?
  }

  /// Where OpenCode runs on the computer: which steps the page lists.
  nonisolated enum Mode: String, Equatable, Sendable, CaseIterable {
    case desktop, cli
  }

  /// The way in: Pairing shows for at least `pairingMinimum` however fast
  /// the computer answers, then Connected for `connectedHold` over the app.
  nonisolated enum Landing: Equatable, Sendable {
    case none
    case pairing(minimumMet: Bool, homeReady: Bool)
    case connected
  }

  nonisolated enum Request: Equatable, Sendable {
    /// Open the scanner.
    case scan
    /// Leave the scanner for the onboarding.
    case cancelScan
    /// The camera read this code; pair with it (the lock already answered with a haptic).
    case scanned(String)
    /// Open the Add Server sheet: its fields blank, or the last failed entry.
    case openManual
    /// Paste into the sheet's link field.
    case pasteLink(String)
    /// The sheet's Connect: pair with the link, or connect to the address.
    case connect
    /// Stop pairing and go back to the onboarding.
    case cancelPairing
    /// The failure's Try Again.
    case tryAgain
    /// The failure's Cancel: back to the onboarding.
    case backToOnboarding
  }

  enum Action: Equatable {
    case appeared
    case disappeared
    case sceneBecameActive
    case modeTapped(Mode)
    case scanTapped
    case cameraChecked(CameraAccess)
    case cancelScanTapped
    case openSettingsTapped
    /// The camera found a code.
    case codeFound(String)
    case lockHeld
    #if DEBUG
    /// The lab's stand-in camera: a tap on its viewfinder reads the clipboard as if it were the code.
    case labViewfinderTapped
    #endif
    case addManuallyTapped
    case manualCancelTapped
    case manualPasteTapped
    case pastedLabelExpired
    case connectTapped
    case cancelPairingTapped
    case tryAgainTapped
    case failureCancelTapped
    /// From `AppFeature`: a pairing or connection started while the onboarding shows.
    case pairingBegan
    case pairingMinimumElapsed
    /// From `AppFeature`: the computer's sessions loaded; the app is ready under the onboarding.
    case homeLanded(name: String)
    /// From `AppFeature`: the pairing failed or was cancelled.
    case pairingEnded
    case landingFinished
    case delegate(Request)
  }

  nonisolated enum CancelID { case lock, pasted, landing, camera }

  @Dependency(\.haptics) var haptics
  @Dependency(\.pairingCamera) var pairingCamera
  @Dependency(\.pasteboard) var pasteboard
  @Dependency(\.openURL) var openURL
  @Dependency(\.accessibilityAnnouncer) var accessibilityAnnouncer
  @Dependency(\.continuousClock) var clock

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .appeared:
        state.isShowing = true
        return .none

      case .disappeared:
        // Nothing it held carries on unseen: a lock can't pair, a landing can't withhold the app.
        state.isShowing = false
        state.isFirstRun = false
        state.lockedCode = nil
        state.isManualOpen = false
        state.landing = .none
        state.landedName = nil
        return .merge(
          .cancel(id: CancelID.lock), .cancel(id: CancelID.pasted),
          .cancel(id: CancelID.camera), .cancel(id: CancelID.landing)
        )

      case .sceneBecameActive:
        guard state.camera != nil else { return .none }
        let access = pairingCamera.access()
        if state.camera != access { state.camera = access }
        return .none

      case let .modeTapped(mode):
        guard mode != state.mode else { return .none }
        state.mode = mode
        haptics.play(.selection)
        return .none

      case .scanTapped:
        let access = pairingCamera.access()
        state.camera = access
        state.lockedCode = nil
        let open: Effect<Action> = .send(.delegate(.scan))
        guard access == .notDetermined else { return open }
        let camera = pairingCamera
        return .merge(open, .run { send in
          await send(.cameraChecked(await camera.requestAccess()))
        }
        .cancellable(id: CancelID.camera, cancelInFlight: true))

      case let .cameraChecked(access):
        state.camera = access
        return .none

      case .cancelScanTapped:
        state.lockedCode = nil
        return .merge(.cancel(id: CancelID.lock), .cancel(id: CancelID.camera), .send(.delegate(.cancelScan)))

      case .openSettingsTapped:
        let openURL = openURL
        return .run { _ in
          guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
          await openURL(url)
        }

      case let .codeFound(text):
        // One code per scan: a QR in frame reports itself many times a second.
        guard state.lockedCode == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .none }
        state.lockedCode = text
        haptics.play(.confirm)
        let clock = clock
        return .run { send in
          try await clock.sleep(for: .seconds(ResonanceTunables.lockHold.value))
          await send(.lockHeld)
        }
        .cancellable(id: CancelID.lock, cancelInFlight: true)

      case .lockHeld:
        guard let code = state.lockedCode else { return .none }
        state.lockedCode = nil
        return .send(.delegate(.scanned(code)))

      #if DEBUG
      case .labViewfinderTapped:
        guard let text = pasteboard.string() else { return .none }
        return .send(.codeFound(text))
      #endif

      case .addManuallyTapped:
        state.isManualOpen = true
        state.manualProblem = nil
        state.linkPasted = false
        return .send(.delegate(.openManual))

      case .manualCancelTapped:
        state.isManualOpen = false
        state.manualProblem = nil
        return .cancel(id: CancelID.pasted)

      case .manualPasteTapped:
        let text = (pasteboard.string() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
          haptics.play(.error)
          state.manualProblem = emptyClipboardMessage
          return .none
        }
        haptics.play(.tap)
        state.manualProblem = nil
        state.linkPasted = true
        let clock = clock
        return .merge(.send(.delegate(.pasteLink(text))), .run { send in
          try await clock.sleep(for: .seconds(ResonanceTunables.pastedHold.value))
          await send(.pastedLabelExpired)
        }
        .cancellable(id: CancelID.pasted, cancelInFlight: true))

      case .pastedLabelExpired:
        state.linkPasted = false
        return .none

      case .connectTapped:
        return .send(.delegate(.connect))

      case .cancelPairingTapped:
        haptics.play(.cancel)
        return .send(.delegate(.cancelPairing))

      case .tryAgainTapped:
        haptics.play(.tap)
        return .send(.delegate(.tryAgain))

      case .failureCancelTapped:
        return .send(.delegate(.backToOnboarding))

      case .pairingBegan:
        // A deep link can start it over the sheet or a code's lock: Pairing replaces both.
        state.landing = .pairing(minimumMet: false, homeReady: false)
        state.isManualOpen = false
        state.manualProblem = nil
        state.lockedCode = nil
        let clock = clock
        return .merge(
          .cancel(id: CancelID.lock), .cancel(id: CancelID.pasted), .cancel(id: CancelID.camera),
          .run { send in
            try await clock.sleep(for: .seconds(ResonanceTunables.pairingMinimum.value))
            await send(.pairingMinimumElapsed)
          }
          .cancellable(id: CancelID.landing, cancelInFlight: true)
        )

      case .pairingMinimumElapsed:
        guard case let .pairing(_, homeReady) = state.landing else { return .none }
        state.landing = .pairing(minimumMet: true, homeReady: homeReady)
        return homeReady ? connect(&state) : .none

      case let .homeLanded(name):
        guard case let .pairing(minimumMet, _) = state.landing else { return .none }
        state.landing = .pairing(minimumMet: minimumMet, homeReady: true)
        state.landedName = name
        return minimumMet ? connect(&state) : .none

      case .pairingEnded:
        guard state.landing != .none else { return .none }
        state.landing = .none
        state.landedName = nil
        return .cancel(id: CancelID.landing)

      case .landingFinished:
        state.landing = .none
        state.landedName = nil
        state.isFirstRun = false
        state.retryLink = nil
        state.retryArrival = nil
        state.manualAttempt = false
        return .none

      case .delegate:
        return .none
      }
    }
  }

  /// Connected appears: the handshake (`.success`, and the computer's name
  /// for VoiceOver), then the app after `connectedHold`.
  private func connect(_ state: inout State) -> Effect<Action> {
    state.landing = .connected
    haptics.play(.success)
    if let name = state.landedName { accessibilityAnnouncer.announce("Connected to \(name)", false) }
    let clock = clock
    return .run { send in
      try await clock.sleep(for: .seconds(ResonanceTunables.connectedHold.value))
      await send(.landingFinished)
    }
    .cancellable(id: CancelID.landing, cancelInFlight: true)
  }
}

/// The sheet's link is neither a pairing link nor a server address.
let resonanceLinkProblemMessage = "Enter a full pairing link from Settings → Pairing or opencode pair --remote."
