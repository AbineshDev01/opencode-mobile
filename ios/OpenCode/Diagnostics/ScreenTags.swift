#if !APP_STORE
import ScrawlKit
#endif
import Sharing
import SwiftUI

/// Names screens on top (`VisibleScreen`, for voice screenshots; in non-App Store
/// builds also recorded with fixed screen/context tags, never message text,
/// session titles, addresses, credentials, or pairing codes).
extension View {
  func screenName(_ name: String) -> some View {
    modifier(VisibleScreenTag(name: name))
  }

#if APP_STORE
  func screenContext(_ key: String, _ value: String?) -> some View { self }
#else
  func screenContext(_ key: String, _ value: String?) -> some View {
    modifier(ScrawlContextTag(key: key, value: value))
  }

  func scrawlAppContext() -> some View {
    modifier(ScrawlAppContext())
  }
#endif
}

private struct VisibleScreenTag: ViewModifier {
  let name: String
#if !APP_STORE
  @Environment(\.isTuningPlayground) private var isTuningPlayground
#endif
  @State private var token = UUID()

  func body(content: Content) -> some View {
#if !APP_STORE
    if isTuningPlayground {
      content
    } else {
      track(content.scrawlScreen(name))
    }
#else
    track(content)
#endif
  }

  private func track(_ view: some View) -> some View {
    view
      .onAppear { VisibleScreen.set(name, token: token, promote: true) }
      .onChange(of: name) { _, name in VisibleScreen.set(name, token: token, promote: false) }
      .onDisappear { VisibleScreen.set(nil, token: token, promote: false) }
  }
}

/// The screen `.screenName` names on top now, for the voice delegator's
/// screenshots: the most recently shown one still visible.
@MainActor
enum VisibleScreen {
  private static var screens: [(token: UUID, name: String)] = []

  static var current: String? { screens.last?.name }

  static func set(_ name: String?, token: UUID, promote: Bool) {
    let index = screens.firstIndex { $0.token == token }
    guard let name else {
      if let index { screens.remove(at: index) }
      return
    }
    if let index, !promote {
      screens[index].name = name
    } else {
      if let index { screens.remove(at: index) }
      screens.append((token, name))
    }
  }
}

#if !APP_STORE
private struct ScrawlContextTag: ViewModifier {
  let key: String
  let value: String?
  @Environment(\.isTuningPlayground) private var isTuningPlayground

  func body(content: Content) -> some View {
    if isTuningPlayground {
      content
    } else {
      content.scrawlContext(key, value)
    }
  }
}

private struct ScrawlAppContext: ViewModifier {
  @Shared(.developerMode) private var developerMode = false
  private let experiments = ExperimentalFeature.allCases.map { feature in
    (feature, Shared(.experimental(feature)))
  }

  func body(content: Content) -> some View {
    let enabled = experiments
      .filter { feature, stored in feature.isActive(stored.wrappedValue) }
      .map(\.0.rawValue)
      .joined(separator: ",")
    content
      .scrawlContext("developerMode", developerMode ? "on" : "off")
      .scrawlContext("experiments", enabled.isEmpty ? nil : enabled)
  }
}
#endif
