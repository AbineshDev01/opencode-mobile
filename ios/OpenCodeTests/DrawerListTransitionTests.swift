import ComposableArchitecture
import Foundation
import Sharing
import Testing
import UIKit
@testable import OpenCode

struct DrawerListTransitionTests {
  private func structure(
    top: [DrawerListItem] = [],
    pinned: [DrawerListItem] = [],
    recents: [DrawerListItem] = [],
    serverID: String = "srv-1",
    search: String = "",
    footer: DrawerListFooter? = nil
  ) -> DrawerListStructure {
    DrawerListStructure(
      sections: [.top: top, .pinned: pinned, .recents: recents],
      serverID: serverID,
      search: search,
      footer: footer
    )
  }

  // MARK: - Recents transitions

  @Test func recentsReorderWhileOpenAnimatesAndCrossDissolvesUnderReduceMotion() {
    let before = structure(recents: [.header(.recents), .session("a"), .session("b"), .session("c")])
    let after = structure(recents: [.header(.recents), .session("c"), .session("a"), .session("b")])

    let normal = DrawerListController.transition(
      previous: before,
      next: after,
      hasApplied: true,
      isDrawerVisible: true
    )
    #expect(normal == .animate)

    let reduced = DrawerListController.transition(
      previous: before,
      next: after,
      hasApplied: true,
      isDrawerVisible: true,
      reducedMotion: true
    )
    #expect(reduced == .reducedCrossDissolve)
  }

  @Test func recentsInsertAtTopWhileOpenAnimatesEvenWithLoadingFooter() {
    let before = structure(
      recents: [.header(.recents), .session("a"), .session("b"), .footer],
      footer: .loading
    )
    let after = structure(
      recents: [.header(.recents), .session("new"), .session("a"), .session("b"), .footer],
      footer: .loading
    )

    let result = DrawerListController.transition(
      previous: before,
      next: after,
      hasApplied: true,
      isDrawerVisible: true
    )
    #expect(result == .animate)
  }

  @Test func recentsDeleteWhileOpenAnimates() {
    let before = structure(recents: [.header(.recents), .session("a"), .session("b"), .session("c")])
    let after = structure(recents: [.header(.recents), .session("a"), .session("c")])

    #expect(
      DrawerListController.transition(
        previous: before,
        next: after,
        hasApplied: true,
        isDrawerVisible: true
      ) == .animate
    )

    let singleBefore = structure(recents: [.header(.recents), .session("a")])
    let singleAfter = structure(recents: [.empty])
    #expect(
      DrawerListController.transition(
        previous: singleBefore,
        next: singleAfter,
        hasApplied: true,
        isDrawerVisible: true
      ) == .animate
    )
  }

  @Test func recentsReorderWhileClosedOrRevealingSnaps() {
    let before = structure(recents: [.header(.recents), .session("a"), .session("b")])
    let after = structure(recents: [.header(.recents), .session("b"), .session("a")])

    #expect(
      DrawerListController.transition(
        previous: before,
        next: after,
        hasApplied: true,
        isDrawerVisible: false
      ) == .none
    )

    #expect(
      DrawerListController.transition(
        previous: before,
        next: after,
        hasApplied: true,
        isDrawerVisible: true,
        isRevealing: true
      ) == .none
    )

    // Pin changes accumulated while the drawer was shut also snap on the opening reveal pass.
    let pinsBefore = structure(pinned: [.header(.pinned), .session("p1")])
    let pinsAfter = structure(pinned: [.header(.pinned), .session("p1"), .session("p2")])
    #expect(
      DrawerListController.transition(
        previous: pinsBefore,
        next: pinsAfter,
        hasApplied: true,
        isDrawerVisible: true,
        isRevealing: true
      ) == .none
    )
  }

  @Test func paginationTailAppendSnaps() {
    let before = structure(
      recents: [.header(.recents), .session("a"), .session("b"), .footer],
      footer: .loading
    )
    let afterMore = structure(
      recents: [.header(.recents), .session("a"), .session("b"), .session("c"), .session("d"), .footer],
      footer: .loading
    )
    let afterEnd = structure(
      recents: [.header(.recents), .session("a"), .session("b"), .session("c"), .session("d")],
      footer: nil
    )

    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterMore,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )
    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterEnd,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )
  }

  @Test func initialUnloadedToPopulatedSnapsWhileLoadedEmptyAnimates() {
    let loadedEmpty = structure(recents: [.empty])
    let bare = structure(recents: [])
    let footerOnly = structure(recents: [.footer], footer: .loading)
    let populated = structure(recents: [.header(.recents), .session("a"), .session("b")])

    // Creating a first session from a settled empty state animates in cleanly.
    #expect(
      DrawerListController.transition(
        previous: loadedEmpty,
        next: populated,
        hasApplied: true,
        isDrawerVisible: true
      ) == .animate
    )
    // Unloaded empty or loading-footer placeholders snap when the first page lands.
    #expect(
      DrawerListController.transition(
        previous: bare,
        next: populated,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )
    #expect(
      DrawerListController.transition(
        previous: footerOnly,
        next: populated,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )
    #expect(
      DrawerListController.transition(
        previous: populated,
        next: populated,
        hasApplied: false,
        isDrawerVisible: true
      ) == .none
    )
  }

  @Test func searchQueryChangeAndPinDragSnap() {
    let before = structure(recents: [.header(.recents), .session("a"), .session("b")], search: "")
    let afterSearch = structure(recents: [.header(.recents), .session("b")], search: "b")

    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterSearch,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )

    // Async search results arriving for the same active query also snap.
    let searchResultsArrived = structure(recents: [.header(.recents), .session("b"), .session("c")], search: "b")
    #expect(
      DrawerListController.transition(
        previous: afterSearch,
        next: searchResultsArrived,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )

    let reordered = structure(recents: [.header(.recents), .session("b"), .session("a")], search: "")
    #expect(
      DrawerListController.transition(
        previous: before,
        next: reordered,
        hasApplied: true,
        isDrawerVisible: true,
        pinDragActive: true
      ) == .none
    )
  }

  @Test func ghostAndServerSwapsKeepDedicatedTransitions() {
    let live = structure(recents: [.header(.recents), .session("a"), .session("b")], serverID: "srv-1")
    let ghosts = structure(recents: [.header(.recents), .ghost(0), .ghost(1)], serverID: "srv-2")
    let liveServer2 = structure(recents: [.header(.recents), .session("x"), .session("y")], serverID: "srv-2")

    #expect(
      DrawerListController.transition(
        previous: live,
        next: ghosts,
        hasApplied: true,
        isDrawerVisible: true,
        hasServerSwap: true
      ) == .serverSwap
    )
    #expect(
      DrawerListController.transition(
        previous: ghosts,
        next: liveServer2,
        hasApplied: true,
        isDrawerVisible: true,
        hasServerSwap: true
      ) == .swapCrossDissolve
    )
    #expect(
      DrawerListController.transition(
        previous: live,
        next: liveServer2,
        hasApplied: true,
        isDrawerVisible: true,
        hasServerSwap: false
      ) == .swapCrossDissolve
    )
    // Ghost placeholders on the same server never trigger layout move animations.
    let sameServerGhosts = structure(recents: [.header(.recents), .ghost(0), .ghost(1)], serverID: "srv-1")
    #expect(
      DrawerListController.transition(
        previous: live,
        next: sameServerGhosts,
        hasApplied: true,
        isDrawerVisible: true,
        hasServerSwap: false
      ) == .none
    )
    #expect(
      DrawerListController.transition(
        previous: sameServerGhosts,
        next: live,
        hasApplied: true,
        isDrawerVisible: true,
        hasServerSwap: false
      ) == .none
    )
  }

  @Test func nonSessionChangesDoNotAnimate() {
    let base = structure(
      top: [],
      pinned: [.header(.pinned), .session("p1")],
      recents: [.header(.recents), .session("a"), .session("b")]
    )
    let withShortcutAndHeader = structure(
      top: [.catchUp],
      pinned: [.header(.pinned), .session("p1")],
      recents: [.session("a"), .session("b"), .archived]
    )

    #expect(
      DrawerListController.transition(
        previous: base,
        next: withShortcutAndHeader,
        hasApplied: true,
        isDrawerVisible: true
      ) == .none
    )
  }

  @Test func pinnedChangesAndEnvironmentGuardsPreserveBehavior() {
    let before = structure(
      pinned: [.header(.pinned), .session("p1")],
      recents: [.header(.recents), .session("a"), .session("b")]
    )
    let afterPin = structure(
      pinned: [.header(.pinned), .session("p1"), .session("a")],
      recents: [.header(.recents), .session("b")]
    )

    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterPin,
        hasApplied: true,
        isDrawerVisible: true
      ) == .animate
    )
    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterPin,
        hasApplied: true,
        isDrawerVisible: true,
        windowAttached: false
      ) == .none
    )
    #expect(
      DrawerListController.transition(
        previous: before,
        next: afterPin,
        hasApplied: true,
        isDrawerVisible: true,
        animationsEnabled: false
      ) == .none
    )
  }

  // MARK: - Host smoke test

  @MainActor
  @Test func hostControllerAppliesAnimatedRecentsReorderInsertAndDeleteCleanly() throws {
    let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
    func session(_ id: String, title: String = "", updated: TimeInterval) -> OpenCodeSession {
      OpenCodeSession(
        id: id,
        title: title.isEmpty ? id : title,
        projectID: "p",
        directory: "/project",
        updatedAt: Date(timeIntervalSince1970: updated)
      )
    }

    let initialState = withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
    } operation: {
      HomeFeature.State(
        server: server,
        snapshot: .init(
          projects: [],
          sessions: [
            session("s1", updated: 300),
            session("s2", updated: 200),
            session("s3", updated: 100),
          ],
          activeSessionIDs: []
        )
      )
    }

    let store = withDependencies {
      $0.defaultInMemoryStorage = InMemoryStorage()
      $0.defaultFileStorage = .inMemory
      $0.continuousClock = ImmediateClock()
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
    } operation: {
      Store(initialState: initialState) { HomeFeature() }
    }

    let inputs = DrawerListInputs(
      selectedSessionID: nil,
      reducedMotion: false,
      increasedContrast: false,
      isDrawerVisible: true,
      customBottom: false,
      hardBottomEdge: false,
      topGap: 0,
      bottomGap: 0,
      style: DrawerListStyle()
    )
    let controller = DrawerListController(
      store: store,
      pinDrag: DrawerPinDrag(),
      timeReveal: DrawerTimeReveal(),
      headerScroll: DrawerHeaderScrollState(),
      shortcutMotion: DrawerShortcutMotion(),
      serverSwap: ServerSwapMotion(),
      inputs: inputs,
      actions: DrawerListActions(select: { _ in }, menu: { _, _ in UIMenu(children: []) }, openCatchUp: {}, openWhatsNew: {})
    )

    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
    window.rootViewController = controller
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    controller.loadViewIfNeeded()
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()
    #expect(controller.items.filter(\.isSession) == [.session("s1"), .session("s2"), .session("s3")])

    // Reorder s3 to the top while also changing its title (combined move + reconfigureItems).
    var reordered = store.state
    reordered.sessions = [
      session("s3", title: "s3 updated", updated: 400),
      session("s1", updated: 300),
      session("s2", updated: 200),
    ]
    store.send(.playgroundReplaceState(reordered))
    controller.view.layoutIfNeeded()
    #expect(controller.items.filter(\.isSession) == [.session("s3"), .session("s1"), .session("s2")])

    // Insert a new session at the top and remove s2.
    var insertedAndDeleted = store.state
    insertedAndDeleted.sessions = [
      session("s4", updated: 500),
      session("s3", title: "s3 updated", updated: 400),
      session("s1", updated: 300),
    ]
    store.send(.playgroundReplaceState(insertedAndDeleted))
    controller.view.layoutIfNeeded()
    #expect(controller.items.filter(\.isSession) == [.session("s4"), .session("s3"), .session("s1")])
  }
}
