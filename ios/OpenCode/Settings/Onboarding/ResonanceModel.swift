import ComposableArchitecture
import CoreGraphics
import Foundation

/// What the Resonance onboarding shows, read from `AppFeature`'s real pairing
/// state (`AppFeature.State.resonanceScreen`): the view draws this and sends
/// actions; it decides nothing itself.
nonisolated struct ResonanceScreen: Equatable, Sendable {
  nonisolated enum Page: Equatable, Sendable {
    /// Pair with your computer: Desktop or CLI steps, Scan Code, Add Server Manually.
    case onboarding
    /// The scanner: a live camera, or no camera (denied, restricted, or none).
    case scan
    /// A code was read or a link pasted: redeeming it, then connecting.
    case pairing(PairingStep)
    /// The first computer answered and its sessions loaded: shown over the app for a beat.
    case connected
    /// Pairing or connecting failed.
    case failure
  }

  nonisolated enum PairingStep: Int, Equatable, Sendable {
    /// Exchanging the one-time code for a token (`connection == .pairing`).
    case redeeming
    /// Racing the computer's addresses (`.connecting`).
    case connecting
    /// Reading its sessions (`.loadingHome`).
    case loadingSessions
  }

  /// A pairing link that arrived on its own (`onOpenURL`), waiting for Pair or Cancel.
  nonisolated struct DeepLink: Equatable, Sendable {
    var id: UUID
    var title: String
    var message: String
  }

  var page: Page = .onboarding
  /// The Add Server sheet, over the onboarding page.
  var isManualOpen = false
  var deepLink: DeepLink?
  var mode: ResonanceFeature.Mode = .desktop
  /// The camera, once the scanner asked; nil before.
  var camera: CameraAccess?
  /// A code was found: the viewfinder tightens before pairing starts.
  var isLocked = false
  /// The computer's address as it reads (`dax-macbook.local`): pairing, connected, failure.
  var host: String?
  /// Connected: the computer's name (“Dax’s MacBook”).
  var computerName: String?
  /// Failure: its title (“Couldn’t Pair”) and its reason (Markdown: `code` spans).
  var failureTitle: String?
  var failureMessage: String?
  /// Failure: a report exists to copy (`AppFeature.State.errorReport`).
  var canCopyErrorReport = false
  /// Why Paste Link didn't pair; shown in place of the scanner's hint.
  var scanProblem: String?
  /// The Add Server sheet's hint, when it says what's wrong (amber).
  var manualProblem: String?
  /// Paste in the sheet just filled the link: its button reads “Pasted”.
  var linkPasted = false
  var isConnectEnabled = false
  /// The server name field's placeholder: the name the typed link suggests, or empty.
  var namePrompt = ""

  /// Over the camera, text and controls are white whatever the appearance.
  var isOverCamera: Bool { page == .scan && camera == .authorized }

  /// The field's placement for what shows.
  var fieldPage: ResonanceFieldPage {
    if isManualOpen { return .manual }
    switch page {
    case .onboarding: return .onboarding
    case .scan: return camera == .authorized ? .scanLive : .scanNoCamera
    case .pairing: return .pairing
    case .connected: return .connected
    case .failure: return .failure
    }
  }

  var fieldState: ResonanceFieldState {
    switch page {
    case .onboarding, .scan: .idle
    case .pairing: .pairing
    case .connected: .connected
    case .failure: .error
    }
  }

  /// How far pairing has come, for the field's lock (0 … 1).
  var progress: Double {
    switch page {
    case let .pairing(step):
      switch step {
      case .redeeming: 0.25
      case .connecting: 0.5
      case .loadingSessions: 0.75
      }
    case .connected: 1
    default: 0
    }
  }
}

/// The field's four states (`st` in the shader): their weights blend on a spring.
nonisolated enum ResonanceFieldState: Int, Equatable, Sendable, CaseIterable {
  case idle, pairing, connected, error
}

/// What the Resonance field draws, in the field view's points (full screen,
/// origin top left). Every number is a spring target: the renderer glides
/// toward it, so a change mid-flight keeps its velocity (`apply()` in the design).
nonisolated struct ResonanceFieldScene: Equatable, Sendable {
  var state: ResonanceFieldState = .idle
  /// The OpenCode mark's centre: the field's source.
  var mark = CGPoint(x: 195, y: 262)
  /// Where the field may live: its radius around the mark, its top and bottom edges.
  var radius: CGFloat = 262
  var maskTop: CGFloat = 58
  var maskBottom: CGFloat = 492
  /// Over the live camera: only the needles draw (premultiplied), the mark
  /// hides, the source widens to the viewfinder, waves travel inward, and the
  /// needles part around the viewfinder.
  var isLive = false
  /// Pairing progress (0 … 1): the computer's wave locks onto the mark's as it grows.
  var progress: Double = 0
  /// The computer's wave, off the top corner, while pairing.
  var showsComputer = false
  var highContrast = false

  /// The scene for a screen on this geometry. `measuredTextTop` is where the
  /// page's text starts (nil: the design's, bottom-anchored);
  /// `isAccessibilitySize` keeps the mark in its band over flowing pages
  /// (the live camera's viewfinder keeps its place).
  static func make(
    _ screen: ResonanceScreen,
    geometry: ResonanceGeometry,
    measuredTextTop: CGFloat? = nil,
    isAccessibilitySize: Bool = false,
    highContrast: Bool = false
  ) -> Self {
    let placement = isAccessibilitySize && screen.fieldPage != .scanLive
      ? geometry.accessiblePlacement
      : geometry.placement(screen.fieldPage, measuredTextTop: measuredTextTop)
    return Self(
      state: screen.fieldState,
      mark: CGPoint(x: geometry.midX, y: placement.markY),
      radius: placement.radius,
      maskTop: placement.maskTop,
      maskBottom: placement.maskBottom,
      isLive: screen.fieldPage == .scanLive,
      progress: screen.progress,
      showsComputer: screen.fieldState == .pairing,
      highContrast: highContrast
    )
  }
}

/// Whether the scanner can use the camera.
nonisolated enum CameraAccess: Equatable, Sendable {
  /// No camera on this device (the simulator).
  case unavailable
  case notDetermined
  case authorized
  case denied
  case restricted
}

/// The pairing camera's permission, behind a dependency so the scanner's
/// states are reachable in tests and in the lab. `liveValue` lives in
/// `ResonanceCamera.swift`.
nonisolated struct PairingCameraClient: Sendable {
  var access: @Sendable () -> CameraAccess = { .unavailable }
  /// Asks for the camera (the system prompt) and returns the answer.
  var requestAccess: @Sendable () async -> CameraAccess = { .unavailable }
}

nonisolated extension PairingCameraClient: TestDependencyKey {
  static let testValue = Self()
}

nonisolated extension DependencyValues {
  var pairingCamera: PairingCameraClient {
    get { self[PairingCameraClient.self] }
    set { self[PairingCameraClient.self] = newValue }
  }
}
