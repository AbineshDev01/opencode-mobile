import ComposableArchitecture
import SwiftUI

struct SessionSettingsView: View {
  let server: OpenCodeServer
  let connectionStatus: HomeFeature.State.ConnectionStatus
  /// The server a switch is connecting to; Settings stays open through it.
  var switchingTo: OpenCodeServer? = nil
  let connectionErrorMessage: String?
  var credentialsRejected = false
  let onSwitchServer: (OpenCodeServer) -> Void
  let onRenameServer: (String) -> Void
  let onRetryConnection: () -> Void
  var onEditServer: () -> Void = {}
  /// Server management on the server page: Home's actions.
  let onServerAction: (HomeFeature.Action) -> Void
  /// Opened from the drawer's Manage Servers…: the server page is pushed
  /// at once.
  var focusesServers = false
  /// Opened from a failed call's card: Voice, and the page under it, are
  /// pushed at once.
  var voicePage: VoiceSettingsPage? = nil
  /// Nil when this build offers no notifications.
  var notifications: StoreOf<HomeFeature>? = nil
  /// Home, for What’s New and the pages its features try.
  let home: StoreOf<HomeFeature>
  /// Settings' stack, for the swipe back and VoiceOver's escape.
  let navigator: SettingsNavigator
  /// Back at the root closes Settings.
  let onClose: () -> Void
  @Shared(.appTheme) private var appTheme = .system
  @Shared(.voiceModeEnabled) private var voiceModeEnabled = false
#if !APP_STORE
  @Shared(.developerMode) private var developerMode = false
#endif
  @Shared(.experimental(.hideModels)) private var hideModelsExperiment = false
  @State private var renamingServer: ServerRenamePrompt?
  /// A failed call's card opens Settings at Voice.
  @State private var showsVoice = false
  @State private var openedVoicePage = false

  var body: some View {
    NavigationStack {
      page
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button("Back", systemImage: "chevron.backward", action: onClose)
              .accessibilityIdentifier("BackButton")
          }
        }
        .background { SettingsNavigationReader(navigator: navigator).frame(width: 0, height: 0) }
    }
    // One level at a time: a pushed page goes back to the one before it, and
    // only the root page closes Settings.
    .accessibilityAction(.escape) { navigator.escape() }
    .hidesFromProblemReports()
    .renameServerAlert($renamingServer) { _, name in onRenameServer(name) }
  }

  private var page: some View {
    List {
      Section {
        ConnectionCard(
          server: server,
          status: connectionStatus,
          switchingTo: switchingTo,
          error: connectionErrorMessage,
          credentialsRejected: credentialsRejected,
          onRetry: onRetryConnection,
          onEditServer: onEditServer,
          // Settings stays open: the card shows the switch, then the new server.
          onSwitch: onSwitchServer,
          onRename: { renamingServer = ServerRenamePrompt(server) },
          onServerAction: onServerAction,
          opensServerPage: focusesServers
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
      }
#if APP_STORE
      // Under the server it describes, as Developer held it before.
      ServerDetailsSettingsSection(server: server)
#endif

      // Preferences: Appearance, Sessions, Voice, and Notifications; then What’s New.
      Section {
        NavigationLink {
          AppearanceSettingsView { home.send(.settings($0)) }
        } label: {
          SettingsRow("Appearance", symbol: "paintpalette.fill", color: .purple, value: appTheme.title)
        }
        .accessibilityIdentifier("settings-appearance")
        NavigationLink {
          SessionsSettingsView(
            defaultDirectory: home.defaultDirectory,
            openAtLaunch: home.openAtLaunch,
            openAtLaunchTitle: home.openAtLaunchTitle
          ) { home.send(.settings($0)) }
        } label: {
          SettingsRow("Sessions", symbol: "bubble.left.fill", color: .blue)
        }
        .accessibilityIdentifier("settings-sessions")
        if ExperimentalFeature.hideModels.isActive(hideModelsExperiment) {
          NavigationLink {
            ModelVisibilitySettingsView(server: home.server)
          } label: {
            SettingsRow("Models", symbol: "cpu", color: .teal)
          }
          .accessibilityIdentifier("settings-models")
        }
        NavigationLink {
          VoiceSettingsView(server: home.server, sessions: home.sessions) { home.send(.settings($0)) }
        } label: {
          SettingsRow("Voice", symbol: "waveform", color: .indigo, value: voiceModeEnabled ? "On" : "Off")
        }
        .accessibilityIdentifier("settings-voice")
        if let notifications {
          NavigationLink {
            NotificationSettingsView(store: notifications)
          } label: {
            SettingsRow("Notifications", symbol: "bell.badge.fill", color: .red,
                        value: notifications.notificationPermission == .enabled ? "On" : "Off")
          }
          .accessibilityIdentifier("settings-notifications")
        }
      }
#if APP_STORE
      Section {
        ControlsAndShortcutsSettingsRow()
        NavigationLink {
          DiagnosticsView(server: server) { home.send(.settings($0)) }
        } label: {
          SettingsRow("About", symbol: "info.circle.fill", color: .gray)
        }
        .accessibilityIdentifier("settings-about")
        if FeedbackConfiguration.isAvailable {
          Button {
            home.send(.feedback(.requested(FeedbackContext(screen: "Settings", instance: server.friendlyName))))
          } label: {
            SettingsRow("Send Feedback", symbol: "text.bubble.fill", color: .green)
          }
          .foregroundStyle(.primary)
          .accessibilityIdentifier("settings-feedback")
        }
        Link(destination: AppLinks.privacyPolicy) {
          SettingsRow("Privacy Policy", symbol: "hand.raised.fill", color: .blue)
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("settings-privacy-policy")
      } footer: {
        Text(AppVersion.current.label)
          .font(.footnote.monospacedDigit())
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .padding(.top, 14)
          .textSelection(.enabled)
          .accessibilityIdentifier("settings-version")
      }
#else
      Section {
        NavigationLink {
          WhatsNewList(store: home)
            .toolbar {
              ToolbarItem(placement: .topBarTrailing) {
                Menu {
                  Toggle("Show in Drawer", isOn: Binding(
                    get: { home.whatsNew.isButtonEnabled },
                    set: { home.send(.whatsNew(.buttonEnabledChanged($0))) }
                  ))
                } label: {
                  Image(systemName: "ellipsis")
                }
                .accessibilityLabel("What’s New options")
              }
            }
        } label: {
          SettingsRow("What’s New", symbol: "sparkles", color: .orange)
        }
        .accessibilityIdentifier("settings-whats-new")
        ControlsAndShortcutsSettingsRow()
        if FeedbackConfiguration.isAvailable {
          Button {
            home.send(.feedback(.requested(FeedbackContext(screen: "Settings", instance: server.friendlyName))))
          } label: {
            SettingsRow("Send Feedback", symbol: "text.bubble.fill", color: .green)
          }
          .foregroundStyle(.primary)
          .accessibilityIdentifier("settings-feedback")
        }
      }
      Section {
        NavigationLink {
          ExperimentalSettingsView { home.send(.settings($0)) }
        } label: {
          ExperimentalSettingsRow()
        }
        .accessibilityIdentifier("settings-experimental")
        NavigationLink {
          DiagnosticsView(server: server) { home.send(.settings($0)) }
        } label: {
          SettingsRow("Developer", symbol: "hammer.fill", color: .teal, value: developerMode ? "On" : "Off")
        }
        .accessibilityIdentifier("settings-developer")
      } footer: {
        VStack(alignment: .leading, spacing: 14) {
          Text("Unfinished features, diagnostics, and live tuning.")
          Text(AppVersion.current.label)
            .font(.footnote.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .textSelection(.enabled)
            .accessibilityIdentifier("settings-version")
        }
      }
#endif
    }
    .listSectionSpacing(.compact)
    .navigationTitle("Settings")
    .screenName("Settings")
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(isPresented: $showsVoice) {
      VoiceSettingsView(server: home.server, sessions: home.sessions, opensPage: voicePage) { home.send(.settings($0)) }
    }
    .onAppear {
      guard voicePage != nil, !openedVoicePage else { return }
      openedVoicePage = true
      showsVoice = true
    }
  }
}

/// What's running: the version derived from git history, the build number,
/// and the commit, stamped in at build time ("Version 0.2.3 (226) · ec7d822").
nonisolated struct AppVersion: Equatable, Sendable {
  var version: String
  var build: String
  var commit: String?

  static let current = AppVersion(info: Bundle.main.infoDictionary ?? [:])
  /// The App Store build shows the version the App Store lists (`appStoreVersion`).
#if APP_STORE
  static let showsStoreVersion = true
#else
  static let showsStoreVersion = false
#endif

  init(version: String, build: String, commit: String?) {
    self.version = version
    self.build = build
    self.commit = commit
  }

  init(info: [String: Any]) {
    // The per-commit version; the App Store version only as a fallback.
    version = (Self.showsStoreVersion ? nil : info["OpenCodeVersion"] as? String)
      ?? info["CFBundleShortVersionString"] as? String ?? "?"
    build = info["CFBundleVersion"] as? String ?? "?"
    commit = (info["OpenCodeCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  var label: String {
    "Version \(version) (\(build))" + (commit.map { " · \($0)" } ?? "")
  }
}
