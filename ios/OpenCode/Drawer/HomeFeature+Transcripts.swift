import ComposableArchitecture
import Foundation

extension HomeFeature {
  /// Stops speculative drawer, prefetch and active-ancestry reads so the selected
  /// session's own foreground requests have the connection to themselves.
  func cancelBackgroundTranscriptReads(
    _ state: inout State,
    including extraSessionIDs: Set<String> = []
  ) -> Effect<Action> {
    let activeIDs = Set(state.backgroundTranscriptReads.keys)
    let cancelledCached = activeIDs.subtracting(extraSessionIDs)
    let refreshing = activeIDs.union(extraSessionIDs)
    for read in state.backgroundTranscriptReads.values { read.cancel() }
    state.backgroundTranscriptReads.removeAll()
    if !extraSessionIDs.isEmpty {
      state.dirtyCachedTranscriptIDs.removeAll { extraSessionIDs.contains($0) }
    }
    for sessionID in cancelledCached.sorted() {
      state.noteDirtyCachedTranscript(sessionID)
    }
    let cancelCached = refreshing.sorted().map { Effect<Action>.cancel(id: CancelID.cachedTranscript($0)) }
    return .merge(
      [
        .cancel(id: CancelID.prefetch),
        .cancel(id: CancelID.activeAncestry),
      ] + cancelCached
    )
  }

  /// Drops an in-flight background read for a session without a cached window
  /// so a live event or status/idle transition never lets `sessionTapped` adopt
  /// a snapshot that predates the change.
  func cancelUncachedBackgroundRead(_ state: inout State, sessionID: String) -> Effect<Action> {
    guard state.transcriptCache[sessionID] == nil,
          let read = state.backgroundTranscriptReads.removeValue(forKey: sessionID) else { return .none }
    read.cancel()
    return .cancel(id: CancelID.cachedTranscript(sessionID))
  }

  /// Re-triggers unresolved active ancestry discovery and drains cached
  /// sessions whose background refresh was cancelled or skipped while a
  /// foreground transcript load had the connection.
  func settleForegroundTranscriptLoad(_ state: inout State) -> Effect<Action> {
    guard state.isConnected, !state.isInitialTranscriptInFlight else { return .none }
    return .merge(
      resolveActiveAncestry(state),
      drainDirtyCachedTranscripts(&state)
    )
  }

  func drainDirtyCachedTranscripts(_ state: inout State) -> Effect<Action> {
    guard state.isConnected, !state.isInitialTranscriptInFlight, !state.dirtyCachedTranscriptIDs.isEmpty else { return .none }
    let dirty = state.dirtyCachedTranscriptIDs
    state.dirtyCachedTranscriptIDs.removeAll()
    return .merge(dirty.enumerated().map { index, sessionID in
      refreshCachedTranscript(&state, sessionID, after: .milliseconds(500 * (index + 1)), force: true)
    })
  }

  /// Resolves unknown parent chains for active sessions after the snapshot
  /// publishes, stepping aside while the foreground session loads its own
  /// transcript so ancestry metadata reads never hold up the list or a switch.
  func resolveActiveAncestry(_ state: State) -> Effect<Action> {
    guard state.isConnected, !state.isInitialTranscriptInFlight else { return .none }
    let unattributed = state.unattributedActiveSessionIDs
    guard !unattributed.isEmpty else { return .none }
    let server = state.server
    let roots = state.sessions.map(\.id)
    let client = openCodeClient
    let policy = NetworkRetry.currentPolicy(default: .request)
    return .run { [clock] send in
      guard let parents = try? await NetworkRetry.run(
        policy,
        idempotency: .idempotent,
        label: "GET /api/session/{id} (activeAncestry)",
        clock: clock,
        operation: { _ throws(OpenCodeClientError) in
          do {
            return try await NetworkRetry.$policy.withValue(.once) {
              try await client.activeSessionParents(server, unattributed, roots)
            }
          } catch let error as OpenCodeClientError {
            throw error
          } catch {
            throw OpenCodeClientError(message: "Couldn’t load active session ancestry")
          }
        }
      ),
      !Task.isCancelled,
      !parents.isEmpty else { return }
      await send(.activeAncestryResolved(parents))
    }
    .cancellable(id: CancelID.activeAncestry, cancelInFlight: true)
  }

  /// Reads a session's transcript again, outside the open one, so opening it
  /// shows what's new at once: one read per session at a time. `freshFor`
  /// skips a session read that recently; `force` replaces a read in flight.
  /// A read wanted now (the drawer opening, a finger on a row) joins one
  /// already sent without a delay instead: it's as fresh as a new one, and
  /// restarting it only throws its head start away. A delayed read follows
  /// changes, so it still replaces whatever is in flight.
  func refreshCachedTranscript(
    _ state: inout State,
    _ sessionID: String,
    after delay: Duration = .zero,
    freshFor: TimeInterval? = nil,
    force: Bool = false
  ) -> Effect<Action> {
    guard sessionID != state.topDetail?.session?.id,
          sessionID != state.sessionDetail?.session?.id,
          state.sessions.contains(where: { $0.id == sessionID }),
          !state.recentlyDeletedIDs.contains(sessionID) else { return .none }
    if let freshFor, let readAt = state.transcriptReadAt[sessionID], now.timeIntervalSince(readAt) < freshFor { return .none }
    // Offline (or reconnecting), a read would only wait out retries; the
    // reconnect's snapshot drains what's marked here.
    guard !state.isInitialTranscriptInFlight, state.isConnected else {
      state.noteDirtyCachedTranscript(sessionID)
      return .none
    }
    state.dirtyCachedTranscriptIDs.removeAll { $0 == sessionID }
    if let existing = state.backgroundTranscriptReads[sessionID] {
      guard force, delay > .zero || !existing.isFetching else { return .none }
      existing.cancel()
    }
    let server = state.server
    let preflight = delay == .zero
      ? openCodeClient.beginTranscript(server, sessionID, SessionFeature.initialFetchLimit, false)
      : nil
    state.backgroundTranscriptReads[sessionID] = delay == .zero ? .fetching(preflight) : .delayed
    return .run { send in
      if delay > .zero { try await clock.sleep(for: delay) }
      guard !Task.isCancelled else { return }
      let items: [OpenCodeTranscriptItem]?
      if let preflight {
        let outcome = await preflight.value(cancelIfUnadopted: true)
        items = try? outcome.result.get()
      } else {
        items = try? await openCodeClient.transcript(server, sessionID, SessionFeature.initialFetchLimit)
      }
      guard !Task.isCancelled else { return }
      await send(.cachedTranscriptRefreshed(sessionID: sessionID, items: items))
    }
    .cancellable(id: CancelID.cachedTranscript(sessionID), cancelInFlight: true)
  }

  /// Warm the transcript cache for the rows most likely to be opened next, so
  /// the first tap renders instantly instead of waiting a round trip. Only the
  /// top few are ever fetched, so the cache stays bounded to the hot set plus
  /// whatever was actually opened. Staggered so it never competes with the
  /// snapshot or an open session's own fetch.
  func prefetchTranscripts(_ state: State) -> Effect<Action> {
    // Keep speculative history off the connection while an initial or
    // foreground transcript request is in flight, and off a server that
    // isn't answering (the reconnect's snapshot prefetches again).
    guard !state.isInitialTranscriptInFlight, state.isConnected else { return .none }
    let openIDs = Set([
      state.sessionDetail?.session?.id,
      state.topDetail?.session?.id,
      state.selectedTranscriptFetch?.sessionID,
    ].compactMap { $0 })
    let byID = Dictionary(state.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let targets: [String]
    if let catchUp = state.catchUp {
      targets = Array(
        catchUp.queue
          .filter { byID[$0] != nil && state.transcriptCache[$0] == nil && !openIDs.contains($0) }
          .prefix(Self.prefetchCount)
      )
    } else {
      targets = state.sessionsByPriority()
        .prefix(Self.prefetchCount)
        .filter { state.transcriptCache[$0.id] == nil && !openIDs.contains($0.id) }
        .map(\.id)
    }
    guard !targets.isEmpty else { return .none }
    let server = state.server
    return .run { send in
      for (index, sessionID) in targets.enumerated() {
        if index > 0 { try await clock.sleep(for: .milliseconds(50)) }
        guard !Task.isCancelled else { return }
        guard let items = try? await openCodeClient.transcript(server, sessionID, SessionFeature.initialFetchLimit) else {
          guard !Task.isCancelled else { return }
          continue
        }
        guard !Task.isCancelled else { return }
        await send(.transcriptPrefetched(sessionID: sessionID, items: items))
      }
    }
    .cancellable(id: CancelID.prefetch, cancelInFlight: true)
  }

  func selectedTranscript(
    server: OpenCodeServer,
    sessionID: String
  ) async -> (Result<[OpenCodeTranscriptItem], OpenCodeClientError>, SessionFeature.AuthoritativeRefresh.PageCursor?) {
    let capture = TranscriptContextCapture()
    let result: Result<[OpenCodeTranscriptItem], OpenCodeClientError> = await TranscriptContextCapture.$current.withValue(capture) {
      do throws(OpenCodeClientError) {
        return .success(try await openCodeClient.transcript(server, sessionID, SessionFeature.firstFrameFetchLimit))
      } catch {
        return .failure(error)
      }
    }
    return (result, capture.take()?.pageCursor)
  }

  /// Routed through the session screen so it records the receipt as its own.
  func acknowledgeShownSubagent(_ sessionID: String, idle: Int64, server: OpenCodeServer) -> Effect<Action> {
    .run { send in
      do {
        try await openCodeClient.viewSession(server, sessionID, idle)
        await send(.sessionDetail(.presented(.viewAcknowledged(sessionID: sessionID, idle: idle))))
      } catch {
        AppLog.network.notice("Subagent view receipt failed: \(OpenCodeClient.logDescription(error))")
      }
    }
    .cancellable(id: CancelID.viewReceipt(sessionID), cancelInFlight: true)
  }

  /// Settles a deferred uncached open's local read mark, seen watermark, and
  /// `POST /view` receipt once both Frame 1 has committed and a fresh, error-free
  /// transcript is in place (leaving failed or unrendered loads unread on both
  /// phone and server until a later retry or foreground refresh succeeds).
  func acknowledgeInitialViewIfReady(_ state: inout State) -> Effect<Action> {
    guard let detail = state.sessionDetail,
          detail.awaitsInitialViewReceipt,
          detail.hasRenderedFirstContentFrame,
          detail.initialTranscriptIsFresh,
          detail.loadError == nil,
          let sessionID = detail.session?.id else { return .none }
    state.sessionDetail?.awaitsInitialViewReceipt = false
    guard detail.readsOnView,
          let session = state.sessions.first(where: { $0.id == sessionID }) else { return .none }
    state.markReadLocally(session)
    state.syncSeenItemsFromOpenDetail(sessionID: sessionID)
    return acknowledgeView(session, server: state.server)
  }

  func acknowledgeView(_ session: OpenCodeSession, server: OpenCodeServer) -> Effect<Action> {
    guard let idle = session.idleMilliseconds else { return .none }
    return .run { send in
      do {
        try await openCodeClient.viewSession(server, session.id, idle)
        await send(.viewAcknowledged(sessionID: session.id, idle: idle))
      } catch { /* Keep the server unread state until an acknowledgment succeeds. */ }
    }
    .cancellable(id: CancelID.viewReceipt(session.id), cancelInFlight: true)
  }
}
