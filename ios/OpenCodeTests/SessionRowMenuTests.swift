import ComposableArchitecture
import Foundation
import Testing
import UIKit
@testable import OpenCode

/// The session rows' press-and-hold menu (`SessionRowMenu`), shared by the
/// drawer and the Inbox Sidebar, and its Rename and Archive; the session
/// header's Archive; the drawer's Archived row.
@MainActor
@Suite(.serialized)
struct SessionRowMenuTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let session = OpenCodeSession(
    id: "ses_a", title: "Audit fixes", projectID: "p", directory: "/project",
    updatedAt: Date(timeIntervalSince1970: 500), idleMilliseconds: 2_000, viewedMilliseconds: 2_000
  )
  private let other = OpenCodeSession(
    id: "ses_b", title: "Other", projectID: "p", directory: "/project",
    updatedAt: Date(timeIntervalSince1970: 400), idleMilliseconds: 2_000, viewedMilliseconds: 1_000
  )

  private func home() -> HomeFeature.State {
    var state = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [OpenCodeProject(id: "p", name: "opencode", directory: "/project")], sessions: [session, other], activeSessionIDs: [])
    )
    state.hasConnected = true
    return state
  }

  private func list(_ state: HomeFeature.State) -> DrawerListModel {
    let inputs = DrawerListInputs(
      selectedSessionID: nil, reducedMotion: false, increasedContrast: false,
      isDrawerVisible: true, customBottom: false, hardBottomEdge: false, topGap: 0, bottomGap: 0,
      style: DrawerListStyle()
    )
    return DrawerListModel.build(state: state, inputs: inputs, liftedID: nil, catchUpMounted: false, whatsNewMounted: false)
  }

  private func rows(_ state: HomeFeature.State) -> [DrawerListItem] {
    (list(state).sections[.pinned] ?? []) + (list(state).sections[.recents] ?? [])
  }

  // MARK: The menu

  /// Rename sits after Pin, Hide and Mute are gone, Archive sits after Read and
  /// before Delete (not destructive), Inbox Sidebar leaves Pin out, Multiple Windows leads.
  @Test func oneMenuForBothListsWithArchiveBeforeDelete() {
    let state = home()
    #expect(state.sessionRowMenu(other, isPinned: false, opensWindows: false) == [[
      .pin(isPinned: false), .rename, .read(isUnread: true), .archive, .delete,
    ]])
    #expect(state.sessionRowMenu(session, isPinned: nil, opensWindows: false) == [[
      .rename, .read(isUnread: false), .archive, .delete,
    ]])
    #expect(state.sessionRowMenu(session, isPinned: true, opensWindows: true) == [
      [.openInNewWindow],
      [.pin(isPinned: true), .rename, .read(isUnread: false), .archive, .delete],
    ])
    #expect(SessionRowMenuItem.rename.title == "Rename")
    #expect(SessionRowMenuItem.rename.systemImage == "pencil")
    #expect(!SessionRowMenuItem.rename.isDestructive)
    #expect(SessionRowMenuItem.archive.title == "Archive")
    #expect(SessionRowMenuItem.archive.systemImage == "archivebox")
    #expect(!SessionRowMenuItem.archive.isDestructive)
    #expect(SessionRowMenuItem.delete.isDestructive)
    #expect(SessionRowMenuItem.rename.action(for: session) == .renameSessionTapped("ses_a"))
    #expect(SessionRowMenuItem.archive.action(for: session) == .inboxSidebar(.archiveTapped(sessionID: "ses_a", title: "Audit fixes")))
    #expect(SessionRowMenuItem.delete.action(for: session) == .deleteSessionTapped("ses_a"))
    #expect(SessionRowMenuItem.read(isUnread: true).action(for: other) == .markRead("ses_b"))
    #expect(SessionRowMenuItem.openInNewWindow.action(for: session) == nil)
  }

  /// Drawer row VoiceOver custom actions expose Rename and omit Hide and Mute
  /// (and only include Unhide when a legacy-hidden row supplies an `unhide` handler).
  @Test func drawerCellVoiceOverActionsIncludeRenameAndOmitHide() throws {
    var renamedCount = 0
    let style = DrawerListStyle()
    let cell = DrawerListSessionCell(frame: CGRect(x: 0, y: 0, width: 320, height: style.rowHeight + style.row.rowGap))
    cell.configure(
      DrawerListRow(
        session: session,
        isPinnedSection: false, selected: false, indicator: .none, muted: false, hidden: true, unread: false, isLifted: false,
        time: "Now", project: nil, server: server,
        reducedMotion: false, increasedContrast: false, style: style
      ),
      actions: DrawerListRowActions(
        select: {}, pressed: {}, menu: { UIMenu(children: []) }, beginDrag: { _, _ in }, lifted: { _ in },
        togglePin: {}, rename: { renamedCount += 1 }, toggleRead: {},
        archive: {}, delete: {}, movePinUp: {}, movePinDown: {}
      ),
      pinDrag: nil,
      iconClient: ProjectIconClient()
    )
    let customActions = try #require(cell.accessibilityRow.accessibilityCustomActions)
    let names = customActions.map(\.name)
    #expect(names == ["Pin", "Rename", "Mark as Unread", "Archive", "Delete"])
    let renameAction = try #require(customActions.first { $0.name == "Rename" })
    #expect(renameAction.actionHandler?(renameAction) == true)
    #expect(renamedCount == 1)
  }

  // MARK: Rename

  /// Holding a row and submitting a new title trims whitespace, plays `.tap`,
  /// calls V2 `PATCH /api/session/{id}`, persists the snapshot, and updates the
  /// currently open session's title.
  @Test func menuRenameTrimsPatchesPersistsAndUpdatesOpenSession() async {
    let renameServer = OpenCodeServer(url: "http://localhost:9101", username: "", password: "")
    let project = OpenCodeProject(id: "p", name: "opencode", directory: "/project")
    var state = HomeFeature.State(
      server: renameServer,
      snapshot: .init(projects: [project], sessions: [session, other], activeSessionIDs: [])
    )
    state.hasConnected = true
    state.sessionDetail = state.makeDetail(for: session)
    state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    let patched = LockIsolated<[String]>([])
    let haptics = LockIsolated<[String]>([])
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.haptics = .recording(haptics)
      $0.openCodeClient.renameSession = { _, id, title in
        patched.withValue { $0.append("\(id):\(title)") }
      }
    }
    defer {
      store.exhaustivity = .off(showSkippedAssertions: false)
      store.state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    }

    await store.send(SessionRowMenuItem.rename.action(for: session)!) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(0), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    #expect(store.state.presentsOverHome)
    #expect(haptics.value.isEmpty)

    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: "  Ship sidebar menu \n")) {
      $0.pendingRename = nil
    }
    #expect(haptics.value == ["tap"])

    var renamed = session
    renamed.title = "Ship sidebar menu"
    let expectedCache = CachedHomeSnapshot(
      serverID: renameServer.persistenceID,
      snapshot: .init(projects: [project], sessions: [renamed, other], activeSessionIDs: []),
      capturedAt: Date(timeIntervalSince1970: 0)
    )
    await store.receive(\.renameSessionResponse) {
      $0.sessions[0].title = "Ship sidebar menu"
      $0.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = expectedCache }
    }
    await store.receive(\.sessionDetail.presented.familySessionRenamed) {
      $0.sessionDetail?.session?.title = "Ship sidebar menu"
      $0.sessionDetail?.familySessions[0].title = "Ship sidebar menu"
    }
    #expect(patched.value == ["ses_a:Ship sidebar menu"])
    await store.finish()
  }

  /// SwiftUI may clear `isPresented` (`.renameSessionCancelled`) before calling
  /// the Rename button action; the submitted title still patches cleanly, and a
  /// subsequent rename prompt gets a fresh UUID so prior cancelled edits don't leak.
  @Test func menuRenameSurvivesDismissBeforeSubmitAndUsesFreshPromptID() async {
    let renameServer = OpenCodeServer(url: "http://localhost:9102", username: "", password: "")
    let project = OpenCodeProject(id: "p", name: "opencode", directory: "/project")
    var state = HomeFeature.State(
      server: renameServer,
      snapshot: .init(projects: [project], sessions: [session, other], activeSessionIDs: [])
    )
    state.hasConnected = true
    state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    let patched = LockIsolated<[String]>([])
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.openCodeClient.renameSession = { _, id, title in
        patched.withValue { $0.append("\(id):\(title)") }
      }
    }
    defer {
      store.exhaustivity = .off(showSkippedAssertions: false)
      store.state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    }

    await store.send(.renameSessionTapped("ses_a")) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(0), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    await store.send(.renameSessionCancelled) {
      $0.pendingRename = nil
    }
    await store.send(.renameSessionTapped("ses_a")) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(1), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    await store.send(.renameSessionCancelled) {
      $0.pendingRename = nil
    }
    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: "Fresh title"))

    var renamed = session
    renamed.title = "Fresh title"
    let expectedCache = CachedHomeSnapshot(
      serverID: renameServer.persistenceID,
      snapshot: .init(projects: [project], sessions: [renamed, other], activeSessionIDs: []),
      capturedAt: Date(timeIntervalSince1970: 0)
    )
    await store.receive(\.renameSessionResponse) {
      $0.sessions[0].title = "Fresh title"
      $0.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = expectedCache }
    }
    #expect(patched.value == ["ses_a:Fresh title"])
    await store.finish()
  }

  /// Blank or unchanged titles dismiss the prompt quietly with no PATCH request.
  @Test func menuRenameSkipsBlankAndUnchangedTitlesQuietly() async {
    let patched = LockIsolated<[String]>([])
    let haptics = LockIsolated<[String]>([])
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.haptics = .recording(haptics)
      $0.openCodeClient.renameSession = { _, id, title in
        patched.withValue { $0.append("\(id):\(title)") }
      }
    }

    await store.send(.renameSessionTapped("missing"))
    await store.send(.renameSessionTapped("ses_a")) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(0), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: "   ")) {
      $0.pendingRename = nil
    }
    await store.send(.renameSessionTapped("ses_a")) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(1), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: " Audit fixes ")) {
      $0.pendingRename = nil
    }
    #expect(patched.value.isEmpty)
    #expect(haptics.value.isEmpty)
  }

  /// A failed rename leaves the title untouched, plays `.error`, shows
  /// “Couldn’t rename session” in the drawer error row, and clears after 3 s.
  @Test func menuRenameFailureKeepsTitleAndShowsNotice() async {
    let clock = TestClock()
    let haptics = LockIsolated<[String]>([])
    let failure = LockIsolated<String>("Offline")
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.uuid = .incrementing
      $0.continuousClock = clock
      $0.haptics = .recording(haptics)
      $0.openCodeClient.renameSession = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: failure.value)
      }
    }

    await store.send(.renameSessionTapped("ses_a")) {
      $0.pendingRename = SessionRenamePrompt(id: UUID(0), sessionID: "ses_a", originalTitle: "Audit fixes")
    }
    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: "New name")) {
      $0.pendingRename = nil
    }
    await store.receive(\.renameSessionResponse) {
      $0.deletionError = "Couldn’t rename session. Offline"
    }
    #expect(store.state.sessions[0].title == "Audit fixes")
    #expect(list(store.state).deletionError == "Couldn’t rename session. Offline")
    #expect(haptics.value == ["tap", "error"])
    await clock.advance(by: .seconds(3))
    await store.receive(\.clearDeletionError) {
      $0.deletionError = nil
    }

    failure.setValue("  ")
    await store.send(.renameSessionSubmitted(sessionID: "ses_a", title: "Another name"))
    await store.receive(\.renameSessionResponse) {
      $0.deletionError = "Couldn’t rename session"
    }
    await clock.advance(by: .seconds(3))
    await store.receive(\.clearDeletionError) {
      $0.deletionError = nil
    }
  }

  /// Even when an open session has not populated `familySessions` yet, a
  /// confirmed rename still syncs `sessionDetail?.session?.title`.
  @Test func menuRenameSyncsOpenSessionWithoutFamilyEntry() async {
    let renameServer = OpenCodeServer(url: "http://localhost:9103", username: "", password: "")
    let project = OpenCodeProject(id: "p", name: "opencode", directory: "/project")
    var state = HomeFeature.State(
      server: renameServer,
      snapshot: .init(projects: [project], sessions: [session], activeSessionIDs: [])
    )
    state.hasConnected = true
    state.sessionDetail = state.makeDetail(for: session)
    state.sessionDetail?.familySessions = []
    state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    let store = TestStore(initialState: state) { HomeFeature() }
    defer {
      store.exhaustivity = .off(showSkippedAssertions: false)
      store.state.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = nil }
    }

    var renamed = session
    renamed.title = "Synced title"
    let expectedCache = CachedHomeSnapshot(
      serverID: renameServer.persistenceID,
      snapshot: .init(projects: [project], sessions: [renamed], activeSessionIDs: []),
      capturedAt: Date(timeIntervalSince1970: 0)
    )
    await store.send(.renameSessionResponse(sessionID: "ses_a", serverID: renameServer.persistenceID, title: "Synced title", error: nil)) {
      $0.sessions[0].title = "Synced title"
      $0.sessionDetail?.session?.title = "Synced title"
      $0.$cachedHomeSnapshots.withLock { $0[renameServer.persistenceID] = expectedCache }
    }
    await store.finish()
  }

  @Test func legacyHiddenRowShowsUnhideOnlyWhenHiddenAndClearsKey() async {
    var state = home()
    let session = state.sessions[0]
    let key = state.sessionKey(session.id)
    #expect(!state.sessionRowMenu(session, isPinned: false, opensWindows: false).flatMap { $0 }.contains(.unhide))
    state.$hiddenSessionKeys.withLock { _ = $0.insert(key) }
    #expect(state.sessionRowMenu(session, isPinned: false, opensWindows: false).flatMap { $0 }.contains(.unhide))

    let played = LockIsolated<[Haptic]>([])
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.haptics.play = { haptic in played.withValue { $0.append(haptic) } }
    }
    await store.send(.unhideSession(session.id)) {
      $0.$hiddenSessionKeys.withLock { _ = $0.remove(key) }
    }
    #expect(played.value == [.selection])
    #expect(!store.state.sessionRowMenu(session, isPinned: false, opensWindows: false).flatMap { $0 }.contains(.unhide))
    await store.finish()
  }

  @Test func staleRenameResponseFromAnotherServerIsIgnored() async {
    let store = TestStore(initialState: home()) { HomeFeature() }
    await store.send(.renameSessionResponse(sessionID: "ses_a", serverID: "other-server", title: "Wrong", error: nil))
    await store.finish()
  }

  /// The menu's Archive: the row leaves the drawer at once, the server
  /// archives it, and it stays gone.
  @Test func menuArchiveArchivesOnTheServerAndRemovesTheRow() async {
    let archived = LockIsolated<[String]>([])
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, id in archived.withValue { $0.append(id) } }
      $0.openCodeClient.viewSession = { _, _, _ throws(OpenCodeClientError) in throw OpenCodeClientError(message: "Offline") }
    }
    #expect(rows(store.state).contains(.session("ses_a")))
    await store.send(SessionRowMenuItem.archive.action(for: session)!) {
      $0.inboxSidebarStatus.archivedIDs = ["ses_a"]
    }
    #expect(!rows(store.state).contains(.session("ses_a")))
    #expect(!store.state.visibleSessions.contains { $0.id == "ses_a" })
    await store.receive(\.inboxSidebar.archiveResponse) {
      $0.inboxSidebarStatus.archivedIDs = []
      $0.sessions[0].archivedMilliseconds = 1_000_000
      $0.$sessionReadDates.withLock { $0["\(server.persistenceID)|ses_a"] = Date(timeIntervalSince1970: 500) }
      $0.setSeenWatermark(SessionSeenWatermark(itemID: nil, viewedMilliseconds: 2_000), for: "ses_a")
      $0.locallyViewedMilliseconds["ses_a"] = 2_000
    }
    #expect(archived.value == ["ses_a"])
    #expect(!rows(store.state).contains(.session("ses_a")))
    #expect(rows(store.state).contains(.session("ses_b")))
    await store.finish()
  }

  /// A refused archive puts the row back and says so above the list.
  @Test func aFailedMenuArchiveRestoresTheRowWithANotice() async {
    let clock = TestClock()
    let store = TestStore(initialState: home()) { HomeFeature() } withDependencies: {
      $0.continuousClock = clock
      $0.openCodeClient.archiveSession = { _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "Offline")
      }
    }
    await store.send(SessionRowMenuItem.archive.action(for: session)!) {
      $0.inboxSidebarStatus.archivedIDs = ["ses_a"]
    }
    await store.receive(\.inboxSidebar.archiveResponse) {
      $0.inboxSidebarStatus.archivedIDs = []
      $0.inboxSidebarStatus.archiveError = "Couldn’t archive “Audit fixes”. Offline"
    }
    let model = list(store.state)
    #expect(rows(store.state).contains(.session("ses_a")))
    #expect(model.sections[.top]?.contains(.deletionError) == true)
    #expect(model.deletionError == "Couldn’t archive “Audit fixes”. Offline")
    await clock.advance(by: .seconds(3))
    await store.receive(\.inboxSidebar.archiveErrorCleared) {
      $0.inboxSidebarStatus.archiveError = nil
    }
    #expect(list(store.state).sections[.top]?.contains(.deletionError) == false)
  }

  /// Archiving the Open at Launch session lets it go back to what it
  /// replaced, as deleting it does.
  @Test func archivingTheOpenAtLaunchSessionClearsIt() async {
    var state = home()
    let serverID = server.persistenceID
    state.$openAtLaunchChoices.withLock { $0[serverID] = .session("ses_a", unchecked: .newSession) }
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, _ in }
      $0.openCodeClient.viewSession = { _, _, _ in }
    }
    store.exhaustivity = .off
    await store.send(.inboxSidebar(.archiveTapped(sessionID: "ses_b", title: "Other")))
    await store.receive(\.inboxSidebar.archiveResponse)
    #expect(store.state.openAtLaunch == .session("ses_a", unchecked: .newSession))
    await store.send(.inboxSidebar(.archiveTapped(sessionID: "ses_a", title: "Audit fixes")))
    await store.receive(\.inboxSidebar.archiveResponse)
    #expect(store.state.openAtLaunch == .newSession)
    #expect(store.state.openAtLaunchTitle == nil)
    await store.finish()
    store.state.$openAtLaunchChoices.withLock { $0[serverID] = nil }
  }

  // MARK: The session header

  /// The header's ⋯ Archive reaches Home's Archive through the session's
  /// delegate; the open session stays open.
  @Test func theSessionMenuArchivesTheSession() async {
    var state = home()
    state.$lastViewedSessionIDs.withLock { $0[server.persistenceID] = "ses_a" }
    state.restoreInitialSession()
    let store = TestStore(initialState: state) { HomeFeature() } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 1_000)
      $0.openCodeClient.archiveSession = { _, _ in }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.transcript = { _, _, _ in [] }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.sessionDetail(.presented(.sessionMenu(.archiveTapped))))
    await store.receive(\.sessionDetail.presented.delegate.archiveSession, "ses_a")
    await store.receive(\.inboxSidebar.archiveTapped)
    await store.receive(\.inboxSidebar.archiveResponse)
    #expect(store.state.sessions.first { $0.id == "ses_a" }?.isArchived == true)
    #expect(store.state.sessionDetail?.session?.id == "ses_a")
    await store.skipInFlightEffects()
    store.state.$lastViewedSessionIDs.withLock { $0[server.persistenceID] = nil }
  }

  // MARK: The drawer's Archived row

  /// After the last row once archived sessions are known non-empty and every
  /// page is read; never while empty/unknown, searching, or paging.
  @Test func theDrawerEndsWithTheArchivedRow() {
    var state = home()
    // Hidden while archived list hasn't loaded yet or is empty.
    #expect(list(state).sections[.recents]?.contains(.archived) == false)
    state.inboxSidebarStatus.archived.sessions = []
    #expect(list(state).sections[.recents]?.contains(.archived) == false)

    let archived = OpenCodeSession(
      id: "ses_arch", title: "Old run", projectID: "p", directory: "/project",
      updatedAt: Date(timeIntervalSince1970: 10), archivedMilliseconds: 10_000
    )
    state.inboxSidebarStatus.archived.sessions = [archived]
    #expect(list(state).sections[.recents]?.last == .archived)
    state.sessionPages.older.next = "cursor"
    #expect(list(state).sections[.recents]?.last == .footer)
    #expect(list(state).sections[.recents]?.contains(.archived) == false)
    state.sessionPages.older.next = nil
    state.search = "Audit"
    #expect(list(state).sections[.recents]?.contains(.archived) == false)
    state.search = ""
    state.sessions = []
    #expect(list(state).sections[.recents] == [.empty, .archived])

    // Hidden again once the last archived session is deleted or unarchived.
    state.inboxSidebarStatus.archived.unarchivingIDs = ["ses_arch"]
    #expect(list(state).sections[.recents] == [.empty])
  }

  /// Empty state renders as soon as snapshotLoaded is true, before SSE flips
  /// hasConnected, preventing a blank drawer flash on first load.
  @Test func emptyDrawerShowsAfterSnapshotBeforeSSEConnects() {
    var state = HomeFeature.State(
      server: server,
      snapshot: .init(projects: [], sessions: [], activeSessionIDs: []),
      loaded: false
    )
    #expect(state.hasConnected == false)
    #expect(list(state).sections[.recents] == [])
    state.snapshotLoaded = true
    #expect(list(state).sections[.recents] == [.empty])
  }
}
