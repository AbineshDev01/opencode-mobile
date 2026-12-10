import Dependencies
import Foundation
import Sharing
import Synchronization

/// Settings › Experimental's sections, in order, all open.
nonisolated enum ExperimentalGroup: String, CaseIterable, Identifiable, Sendable {
  case composer, calls, drawer, transcript

  var id: String { rawValue }

  var title: String {
    switch self {
    case .composer: "Composer"
    case .calls: "Calls"
    case .transcript: "Transcript"
    case .drawer: "Drawer"
    }
  }

  /// The group's experiments, in Settings order.
  var features: [ExperimentalFeature] { ExperimentalFeature.allCases.filter { $0.group == self } }
}

nonisolated extension ExperimentalFeature {
  /// Switches of removed experiments (Session Switcher, Title Is the Switch,
  /// Floating Call, Call Tray, the Model Picker menu and the switches before
  /// it, Welcome Preview) and of ones now always on (Composer Autocomplete,
  /// Server Flow, New Plus Menu, Project Icons, Image Link Previews, Living
  /// Orb, New Messages Divider, Open Links from Calls, Audio in Calls, Server
  /// Details, Server Voice, One Picker), with the call-style migration's
  /// markers. Nothing reads them; they're cleared at launch.
  static let retiredKeys = [
    "experimental-session-switcher", "experimental-server-title-switch",
    "experimental-composer-autocomplete", "experimental-server-flow",
    "experimental-plus-menu-sheet", "experimental-project-icons",
    "experimental-floating-call", "experimental-call-tray",
    "call-style-migrated-living-orb", "call-style-migrated-orb-default",
    "experimental-model-picker", "experimental-new-model-picker", "experimental-custom-model-picker",
    "experimental-welcome-preview",
  ] + [
    "image-link-previews", "living-orb", "new-messages-divider",
    "open-links-from-calls", "audio-in-calls", "server-details", "server-voice",
    "one-picker",
  ].flatMap {
    ["experimental-\($0)", "experimental-all-skip-\($0)", "experimental-all-saved-\($0)"]
  }

  static func removeRetiredSwitches(in defaults: UserDefaults) {
    for key in retiredKeys { defaults.removeObject(forKey: key) }
  }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
  /// One experimental feature's switch, off by default.
  nonisolated static func experimental(_ feature: ExperimentalFeature) -> Self {
    Self[.appStorage("experimental-\(feature.rawValue)"), default: false]
  }
}

/// The experimental switches as reducers read them, overridable in tests.
nonisolated struct ExperimentalFeatures: Sendable {
  var isEnabled: @Sendable (ExperimentalFeature) -> Bool

  func callAsFunction(_ feature: ExperimentalFeature) -> Bool { isEnabled(feature) }
}

#if !APP_STORE
private nonisolated final class ExperimentalFeaturesCache: Sendable {
  private struct Box: @unchecked Sendable {
    weak var defaults: UserDefaults?
    var values: [ExperimentalFeature: Bool] = [:]
  }

  private struct State: Sendable {
    var entries: [ObjectIdentifier: Box] = [:]
    /// Monotonically bumped on every `UserDefaults.didChangeNotification` so an
    /// in-flight read outside the lock cannot store a stale value after invalidation.
    var generation: UInt64 = 0
  }

  private let state = Mutex<State>(State())
  private nonisolated(unsafe) var observer: NSObjectProtocol?

  init() {
    observer = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification,
      object: nil,
      queue: nil
    ) { [weak self] notification in
      guard let self else { return }
      let key = (notification.object as? UserDefaults).map(ObjectIdentifier.init)
      self.state.withLock { state in
        state.generation &+= 1
        if let key {
          state.entries.removeValue(forKey: key)
        } else {
          state.entries.removeAll()
        }
      }
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func isEnabled(_ feature: ExperimentalFeature, in defaults: UserDefaults) -> Bool {
    let id = ObjectIdentifier(defaults)
    let lookup = state.withLock { state -> (hit: Bool?, generation: UInt64) in
      if let box = state.entries[id], box.defaults === defaults, let cached = box.values[feature] {
        return (cached, state.generation)
      }
      return (nil, state.generation)
    }
    if let hit = lookup.hit { return hit }
    // Match `@Shared(.appStorage)` boolean decoding so string values like "YES" stay false.
    let value = defaults.object(forKey: "experimental-\(feature.rawValue)") as? Bool ?? false
    state.withLock { state in
      guard state.generation == lookup.generation else { return }
      if state.entries.count > 16 {
        state.entries = state.entries.filter { $0.value.defaults != nil }
      }
      var box = state.entries[id]
      if box?.defaults !== defaults {
        box = Box(defaults: defaults, values: [:])
      }
      box?.values[feature] = value
      state.entries[id] = box
    }
    return value
  }
}
#endif

nonisolated extension ExperimentalFeatures: DependencyKey {
#if !APP_STORE
  private static let cache = ExperimentalFeaturesCache()
#endif

  static let liveValue = ExperimentalFeatures { feature in
#if APP_STORE
    // The App Store build has no Experimental page: every experiment is off.
    return false
#else
#if DEBUG || PERF
    if labEnabled.contains(feature) { return true }
#endif
    @Dependency(\.defaultAppStorage) var defaults
    return cache.isEnabled(feature, in: defaults)
#endif
  }

#if DEBUG || PERF
  /// Lab runs turn experiments on with `OPENCODE_LAB_EXPERIMENTS=in-app-browser,…`.
  static let labEnabled: Set<ExperimentalFeature> = Set(
    (ProcessInfo.processInfo.environment["OPENCODE_LAB_EXPERIMENTS"] ?? "")
      .split(separator: ",")
      .compactMap { ExperimentalFeature(rawValue: String($0)) }
  )
#endif

  static let testValue = ExperimentalFeatures { _ in false }

  /// Every experiment on, or only `features`.
  static func enabling(_ features: Set<ExperimentalFeature> = Set(ExperimentalFeature.allCases)) -> Self {
    ExperimentalFeatures { features.contains($0) }
  }
}

nonisolated extension DependencyValues {
  var experimentalFeatures: ExperimentalFeatures {
    get { self[ExperimentalFeatures.self] }
    set { self[ExperimentalFeatures.self] = newValue }
  }
}
