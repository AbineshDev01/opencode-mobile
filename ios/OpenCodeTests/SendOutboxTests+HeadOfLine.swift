import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

extension SendOutboxTests {
  @Test
  func failedSendDoesNotHeadOfLineBlockLaterSends() async {
    let posts = Posts([])
    var state = SessionFeature.State(server: server, session: session)
    state.draft = "first"
    let first = first
    let store = store(state, posts: posts) { id, attempt throws(OpenCodeClientError) in
      if id == first, attempt == 1 {
        throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
      }
    }

    await store.send(.sendTapped)
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [first])

    await type("second", into: store)
    await store.send(.sendTapped)
    await type("third", into: store)
    await store.send(.sendTapped)
    await waitForAdmission(of: [second, third], in: store)

    #expect(posts.value.map(\.id) == [first, second, third], "Later sends must drain in FIFO order despite earlier failed send")
    #expect(store.state.failedSends.ids == [first], "Failed first send remains retryable")
    #expect(store.state.deliveryNotes.isEmpty, "Draining sends are not blocked behind failed send")

    await store.send(.failedSendRetryTapped(first))
    await waitForAdmission(of: [first, second, third], in: store)
    #expect(posts.value.map(\.id) == [first, second, third, first], "Retrying failed send later delivers cleanly with no duplicates")
    #expect(store.state.failedSends.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func retryingFailedSendWhileAnotherIsInFlightPreservesFIFOWithoutDeadlock() async {
    let posts = Posts([])
    let secondGate = Gate()
    let first = first
    let second = second
    var state = SessionFeature.State(server: server, session: session)
    state.draft = "first"
    let store = store(state, posts: posts) { id, attempt throws(OpenCodeClientError) in
      if id == first, attempt == 1 {
        throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
      }
      if id == second {
        await secondGate.wait()
      }
    }

    await store.send(.sendTapped)
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [first])

    await type("second", into: store)
    await store.send(.sendTapped)
    await type("third", into: store)
    await store.send(.sendTapped)
    await settle()
    #expect(posts.value.map(\.id) == [first, second], "Second is in flight while third waits behind it")

    // Retry first while second is in flight and third is waiting.
    await store.send(.failedSendRetryTapped(first))
    #expect(store.state.failedSends.isEmpty)
    #expect(store.state.queuedInputs.map(\.id) == [third, first])

    secondGate.open()
    await waitForAdmission(of: [first, second, third], in: store)
    #expect(posts.value.map(\.id) == [first, second, third, first], "In-flight second finishes, then waiting third, then retried first")
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func retryingNonHeadFailedSendAfterStopPostsImmediatelyAndDoesNotWedgeWorking() async {
    let posts = Posts([])
    let slow = Gate()
    let first = first
    let transient = transient
    let store = store(running(draft: "first"), posts: posts, post: { id, attempt throws(OpenCodeClientError) in
      guard id == first, attempt == 1 else { return }
      await slow.wait()
      throw transient
    }, dependencies: {
      $0.openCodeClient.interrupt = { _, _ in true }
    })

    await store.send(.sendTapped)
    await type("second", into: store)
    await store.send(.sendTapped)
    await type("third", into: store)
    await store.send(.sendTapped)
    await settle()

    await store.send(.interruptTapped)
    #expect(store.state.failedSends.ids == [second, third])
    await store.receive(\.interruptAcknowledged)
    slow.open()
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [second, third, first])

    // Run ends so session is idle with three held sends; first is at index 0 in the outbox.
    await store.send(.externalRunStateChanged(isRunning: false))
    #expect(!store.state.isRunning)

    // Retry the non-head failed send (second): it must post immediately despite first remaining held.
    await store.send(.failedSendRetryTapped(second))
    await waitForAdmission(of: [second], in: store)
    #expect(posts.value.map(\.id) == [first, second])
    #expect(store.state.failedSends.ids == [third, first])
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func failedSendDuringWorkingSessionDoesNotBlockSteeringAndQueuedMessages() async {
    let posts = Posts([])
    let slow = Gate()
    let first = first
    let store = store(running(draft: "first"), posts: posts) { id, attempt throws(OpenCodeClientError) in
      if id == first, attempt == 1 {
        await slow.wait()
        throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
      }
    }

    await store.send(.sendTapped)
    await type("second", into: store)
    await store.send(.sendTapped)
    await type("third", into: store)
    await store.send(.queueTapped)
    slow.open()

    await store.receive(\.promptFailed)
    await waitForAdmission(of: [second, third], in: store)
    #expect(posts.value.map(\.id) == [first, second, third])
    #expect(posts.value.map(\.delivery) == [.steer, .steer, .queue])
    #expect(store.state.isRunning)
    #expect(store.state.failedSends.ids == [first])
    #expect(store.state.deliveryNotes.isEmpty)

    await store.send(.failedSendRetryTapped(first))
    await waitForAdmission(of: [first, second, third], in: store)
    #expect(posts.value.map(\.id) == [first, second, third, first])
    #expect(store.state.failedSends.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func multipleFailedSendsAtHeadAndRetryFailingAgainDoNotBlockLaterSends() async {
    let posts = Posts([])
    let first = first
    let second = second
    let fourth = "msg_00000000000400000000000000"
    var state = SessionFeature.State(server: server, session: session)
    state.draft = "first"
    let store = store(state, posts: posts) { id, attempt throws(OpenCodeClientError) in
      if id == first {
        throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
      }
      if id == second, attempt == 1 {
        throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
      }
    }

    await store.send(.sendTapped)
    await store.receive(\.promptFailed)
    await type("second", into: store)
    await store.send(.sendTapped)
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [first, second])

    // Third drains even with two failed sends at the head.
    await type("third", into: store)
    await store.send(.sendTapped)
    await waitForAdmission(of: [third], in: store)
    #expect(posts.value.map(\.id) == [first, second, third])

    // Retrying first fails again, yet fourth still drains cleanly.
    await store.send(.failedSendRetryTapped(first))
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [second, first])

    await type("fourth", into: store)
    await store.send(.sendTapped)
    await waitForAdmission(of: [fourth], in: store)
    #expect(posts.value.map(\.id) == [first, second, third, first, fourth])

    // Deleting first and retrying second succeeds cleanly.
    await store.send(.failedSendDeleteTapped(first))
    await store.send(.failedSendRetryTapped(second))
    await waitForAdmission(of: [second], in: store)
    #expect(posts.value.map(\.id) == [first, second, third, first, fourth, second])
    #expect(store.state.failedSends.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func reconnectAndForegroundStartWaitingSendsBehindFailedSend() async {
    let posts = Posts([])
    let outbox = PromptOutbox()
    let failedPending = SessionFeature.PendingPrompt(
      messageID: first, text: "first", attachments: [], requestEpoch: 1
    )
    let waitingPending = SessionFeature.PendingPrompt(
      messageID: second, text: "second", attachments: [], requestEpoch: 2
    )
    outbox.seedPersisted(
      RestoredOutboxEntry(
        serverID: server.persistenceID,
        sessionID: session.id,
        draftID: nil,
        directory: session.directory,
        newSessionID: session.id,
        createdSession: session,
        pending: failedPending,
        isHeld: true,
        backgroundKey: nil,
        updatedAt: Date(timeIntervalSince1970: 100)
      ),
      job: { _ in .failed(sessionID: session.id, created: nil, OpenCodeClientError(message: "Bad request", statusCode: 400)) }
    )
    outbox.seedPersisted(
      RestoredOutboxEntry(
        serverID: server.persistenceID,
        sessionID: session.id,
        draftID: nil,
        directory: session.directory,
        newSessionID: session.id,
        createdSession: session,
        pending: waitingPending,
        isHeld: false,
        backgroundKey: nil,
        updatedAt: Date(timeIntervalSince1970: 101)
      ),
      job: { [posts, second] _ in
        posts.withValue { $0.append((second, .steer)) }
        return .sent(sessionID: "ses_1", created: nil)
      }
    )

    var state = SessionFeature.State(server: server, session: session)
    state.failedSends = [SessionFeature.FailedSend(pending: failedPending, reason: "Bad request")]
    let store = store(state, posts: posts, dependencies: {
      $0.promptOutbox = outbox
    })

    await store.send(.eventStreamConnected(server))
    await settle()
    #expect(posts.value.map(\.id) == [second], "Reconnect starts waiting sends without being blocked by held head")
    #expect(store.state.failedSends.ids == [first])
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func foregroundReturnStartsWaitingSendsBehindFailedSend() async {
    let posts = Posts([])
    let outbox = PromptOutbox()
    let failedPending = SessionFeature.PendingPrompt(
      messageID: first, text: "first", attachments: [], requestEpoch: 1
    )
    let waitingPending = SessionFeature.PendingPrompt(
      messageID: second, text: "second", attachments: [], requestEpoch: 2
    )
    outbox.seedPersisted(
      RestoredOutboxEntry(
        serverID: server.persistenceID,
        sessionID: session.id,
        draftID: nil,
        directory: session.directory,
        newSessionID: session.id,
        createdSession: session,
        pending: failedPending,
        isHeld: true,
        backgroundKey: nil,
        updatedAt: Date(timeIntervalSince1970: 100)
      ),
      job: { _ in .failed(sessionID: session.id, created: nil, OpenCodeClientError(message: "Bad request", statusCode: 400)) }
    )
    outbox.seedPersisted(
      RestoredOutboxEntry(
        serverID: server.persistenceID,
        sessionID: session.id,
        draftID: nil,
        directory: session.directory,
        newSessionID: session.id,
        createdSession: session,
        pending: waitingPending,
        isHeld: false,
        backgroundKey: nil,
        updatedAt: Date(timeIntervalSince1970: 101)
      ),
      job: { [posts, second] _ in
        posts.withValue { $0.append((second, .steer)) }
        return .sent(sessionID: "ses_1", created: nil)
      }
    )

    var state = SessionFeature.State(server: server, session: session)
    state.isSceneActive = false
    state.isBackgrounded = true
    state.failedSends = [SessionFeature.FailedSend(pending: failedPending, reason: "Bad request")]
    let store = store(state, posts: posts, dependencies: {
      $0.promptOutbox = outbox
    })

    await store.send(.sceneActiveChanged(true))
    await settle()
    #expect(posts.value.map(\.id) == [second], "Returning to foreground starts waiting sends without being blocked by held head")
    #expect(store.state.failedSends.ids == [first])
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func draftStopWithFailedSendKeepsSingleLaneAndSessionContentsVisibilityOnRetry() async {
    let project = OpenCodeProject(id: "p", name: "project", directory: "/project")
    let created = OpenCodeSession(id: "ses_new", title: "New session", projectID: "p", directory: "/project", updatedAt: .distantPast)
    let posts = Posts([])
    let outbox = PromptOutbox()
    let secondCreateGate = Gate()
    let fourthPostGate = Gate()
    let createAttempts = LockIsolated(0)
    let fourth = "msg_00000000000400000000000000"

    var state = SessionFeature.State(server: server, draftProject: project, projects: [project])
    state.draft = "first"
    let store = store(state, posts: posts, post: { id, _ throws(OpenCodeClientError) in
      if id == fourth {
        await fourthPostGate.wait()
      }
    }, dependencies: {
      $0.promptOutbox = outbox
      $0.openCodeClient.createSession = { _, _, _ throws(OpenCodeClientError) in
        let attempt = createAttempts.withValue { count -> Int in
          count += 1
          return count
        }
        switch attempt {
        case 1:
          throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
        case 2:
          await secondCreateGate.wait()
          throw OpenCodeClientError(message: "The server returned HTTP 400.", statusCode: 400)
        default:
          return created
        }
      }
      $0.openCodeClient.getSession = { _, _ in created }
    })

    // 1. First draft send fails createSession and remains held in the draft lane.
    await store.send(.sendTapped)
    await store.receive(\.promptFailed)
    #expect(store.state.failedSends.ids == [first])
    #expect(store.state.outboxDraftID == first)

    // 2. Second draft send begins createSession, exposing Stop while running.
    await type("second", into: store)
    await store.send(.sendTapped)
    #expect(store.state.isRunning)
    await settle()

    // 3. Stop cancels the second send without orphaning the draft lane held by the first send.
    await store.send(.interruptTapped)
    #expect(store.state.draft == "second")
    #expect(store.state.failedSends.ids == [first])
    #expect(store.state.outboxDraftID == first, "Draft lane stays anchored while failed sends remain")
    secondCreateGate.open()
    await settle()

    // 4. Third send reuses the same draft lane, creates the session, and delivers.
    await type("third", into: store)
    await store.send(.sendTapped)
    await store.receive(\.sessionCreated)
    await waitForAdmission(of: [third], in: store)
    #expect(store.state.session?.id == created.id)
    #expect(store.state.failedSends.ids == [first])

    // 5. Fourth send is in flight on the session lane when the user retries the first send.
    await type("fourth", into: store)
    await store.send(.sendTapped)
    await settle()
    #expect(posts.value.map(\.id) == [third, fourth])

    await store.send(.failedSendRetryTapped(first))
    await settle()
    #expect(posts.value.map(\.id) == [third, fourth], "Retried first send must serialize behind fourth on the single session lane")
    #expect(
      outbox.contents(serverKey: server.persistenceID, sessionID: created.id).unsent.map(\.messageID) == [fourth, first],
      "Retried first send is visible in the session's outbox contents"
    )

    fourthPostGate.open()
    await waitForAdmission(of: [fourth, first], in: store)
    #expect(posts.value.map(\.id) == [third, fourth, first])
    #expect(
      outbox.contents(serverKey: server.persistenceID, sessionID: created.id).admitted.map(\.messageID) == [third, fourth, first]
    )
    #expect(store.state.failedSends.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test
  func retryingHeldSendFromStaleLaneMigratesToResolvedSessionLane() async {
    let outbox = PromptOutbox()
    let secondGate = Gate()
    let started = LockIsolated<[String]>([])
    let firstPending = SessionFeature.PendingPrompt(messageID: first, text: "first", attachments: [], requestEpoch: 1)
    let secondPending = SessionFeature.PendingPrompt(messageID: second, text: "second", attachments: [], requestEpoch: 2)

    // Hold first on a draft lane that never aliased to session.id.
    let firstFailed = outbox.enqueue(firstPending, lane: .draft(first), serverKey: server.persistenceID) { _ in
      .failed(sessionID: nil, created: nil, OpenCodeClientError(message: "Bad request", statusCode: 400))
    }
    for await _ in firstFailed {}

    // Start second on the session lane and keep it in flight.
    let secondStream = outbox.enqueue(secondPending, lane: .session(session.id), serverKey: server.persistenceID) { [started, second, session] _ in
      started.withValue { $0.append(second) }
      await secondGate.wait()
      return .sent(sessionID: session.id, created: nil)
    }
    await settle()
    #expect(started.value == [second])

    // Retrying first against .session(session.id) must move it out of the stale draft lane
    // onto the resolved session lane so it serializes behind second and appears in contents.
    let retryStream = outbox.enqueue(firstPending, lane: .session(session.id), serverKey: server.persistenceID) { [started, first, session] _ in
      started.withValue { $0.append(first) }
      return .sent(sessionID: session.id, created: nil)
    }
    await settle()
    #expect(started.value == [second], "Retried send must not run concurrently on the stale draft lane")
    #expect(
      outbox.contents(serverKey: server.persistenceID, sessionID: session.id).unsent.map(\.messageID) == [second, first]
    )

    secondGate.open()
    for await _ in secondStream {}
    for await _ in retryStream {}
    #expect(started.value == [second, first])
    #expect(
      outbox.contents(serverKey: server.persistenceID, sessionID: session.id).admitted.map(\.messageID) == [second, first]
    )
  }

}
