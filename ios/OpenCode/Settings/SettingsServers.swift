import Sharing
import SwiftUI

/// Settings' saved servers: the one in use checked, a tap switches, and each
/// has Rename, Edit (address, password, headers) and Remove; Add Server pairs
/// or takes an address. It lives on the server page, which the connection
/// card and the drawer's Manage Servers… open. The scanner and the forms
/// present over Settings (an overlay on Home, not a sheet), so Cancel returns here.
struct SettingsServersSection: View {
  let current: OpenCodeServer
  /// The server in use couldn't connect (a rejected password, an address
  /// that answers nothing): its edit is offered outright.
  let status: HomeFeature.State.ConnectionStatus
  let connectionErrorMessage: String?
  /// The page above already offers its own edit (a refused password).
  var offersEditCurrent = true
  let send: (HomeFeature.Action) -> Void
  /// Switching returns to the connection card, which shows it.
  let onSwitch: (OpenCodeServer) -> Void
  @Shared(.savedServers) private var savedServers
  @State private var renaming: ServerRenamePrompt?
  @State private var removing: OpenCodeServer?

  private var servers: [OpenCodeServer] {
    // A steady order, so rows never move as servers are used.
    switchableServers(current: current, saved: savedServers)
      .sorted { $0.friendlyName.localizedStandardCompare($1.friendlyName) == .orderedAscending }
  }

  var body: some View {
    Section {
      ForEach(servers, id: \.persistenceID) { server in
        row(server, isCurrent: server.persistenceID == current.persistenceID)
      }
      if offersEditCurrent, connectionErrorMessage != nil || status == .disconnected {
        Button {
          send(.editServerRequested(current))
        } label: {
          Label("Edit \(current.friendlyName)…", systemImage: "exclamationmark.triangle")
        }
        .accessibilityIdentifier("settings-edit-current-server")
      }
      Menu {
        Button("Scan Pairing Code", systemImage: "qrcode.viewfinder") { send(.pairServerRequested) }
        Button("Enter Address", systemImage: "keyboard") { send(.addServerRequested) }
      } label: {
        Text("Add Server")
      }
      .accessibilityIdentifier("settings-add-server")
    } header: {
      Text("Servers")
    }
    .renameServerAlert($renaming) { send(.serverRenamed($0, $1)) }
    .confirmationDialog(
      "Remove \(removing?.friendlyName ?? "Server")?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible,
      presenting: removing
    ) { server in
      Button("Remove Server", role: .destructive) { send(.serverRemovalConfirmed(server)) }
    } message: { _ in
      Text("This forgets the address and password on this iPhone. Sessions on the server are not affected.")
    }
  }

  private func row(_ server: OpenCodeServer, isCurrent: Bool) -> some View {
    HStack(spacing: 8) {
      Button {
        if !isCurrent { onSwitch(server) }
      } label: {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 2) {
            Text(server.friendlyName)
              .foregroundStyle(.primary)
              .lineLimit(1)
            Text(server.host)
              .font(.footnote)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          Spacer(minLength: 0)
          if isCurrent {
            Image(systemName: "checkmark")
              .font(.body.weight(.semibold))
              .foregroundStyle(.tint)
              .accessibilityHidden(true)
          }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(server.friendlyName)
      .accessibilityValue(isCurrent ? "Current server, \(server.host)" : server.host)
      .accessibilityHint(isCurrent ? "" : "Switches to this server")
      .accessibilityIdentifier("settings-server-\(server.friendlyName)")
      Menu {
        actions(server, isCurrent: isCurrent)
      } label: {
        Image(systemName: "ellipsis.circle")
          .font(.body)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .accessibilityLabel("\(server.friendlyName) options")
      .padding(.trailing, -8)
    }
    .contextMenu { actions(server, isCurrent: isCurrent) }
  }

  @ViewBuilder private func actions(_ server: OpenCodeServer, isCurrent: Bool) -> some View {
    Button("Rename…", systemImage: "pencil") {
      renaming = ServerRenamePrompt(server)
    }
    Button("Edit…", systemImage: "slider.horizontal.3") {
      send(.editServerRequested(server))
    }
    // The server in use can't be removed; switch away first.
    if !isCurrent {
      Button("Remove…", systemImage: "trash", role: .destructive) {
        removing = server
      }
    }
  }
}

struct ServerRenamePrompt: Equatable {
  let id: UUID
  var server: OpenCodeServer
  var draft: String

  init(_ server: OpenCodeServer, id: UUID = UUID()) {
    self.id = id
    self.server = server
    self.draft = server.name ?? ""
  }

  var fallbackName: String {
    var unnamed = server
    unnamed.name = nil
    return unnamed.friendlyName
  }
}

private struct RenameServerAlertModifier: ViewModifier {
  @Binding var prompt: ServerRenamePrompt?
  let onSave: (OpenCodeServer, String) -> Void
  @State private var edited: (id: UUID, text: String)?

  private func currentDraft(for current: ServerRenamePrompt) -> String {
    edited?.id == current.id ? (edited?.text ?? current.draft) : current.draft
  }

  func body(content: Content) -> some View {
    content
      .alert(
        "Rename Server",
        isPresented: Binding(
          get: { prompt != nil },
          set: { if !$0 { prompt = nil } }
        ),
        presenting: prompt
      ) { current in
        TextField(
          "Name",
          text: Binding(
            get: { currentDraft(for: current) },
            set: { edited = (current.id, $0) }
          ),
          prompt: Text(current.fallbackName)
        )
        .textInputAutocapitalization(.words)
        Button("Cancel", role: .cancel) {}
        Button("Save") { onSave(current.server, currentDraft(for: current)) }
      } message: { current in
        Text("Only this iPhone uses the name. Leave it blank for “\(current.fallbackName)”.")
      }
  }
}

extension View {
  func renameServerAlert(
    _ prompt: Binding<ServerRenamePrompt?>,
    onSave: @escaping (OpenCodeServer, String) -> Void
  ) -> some View {
    modifier(RenameServerAlertModifier(prompt: prompt, onSave: onSave))
  }
}
