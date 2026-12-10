import ComposableArchitecture
#if DEBUG && canImport(HotReloadUI)
import HotReloadUI
#endif
import SwiftUI

// MARK: - Transcript

/// Owns everything below the nav bar and above the composer. UIKit owns the
/// scroll mechanics; SwiftUI continues to render each transcript entry.
struct SessionTranscriptView: View {
  let store: StoreOf<SessionFeature>
  let scrollEdgeBridge: SessionScrollEdgeBridge
  let dismissKeyboard: () -> Void
  let onPreviewImage: (TranscriptImagePreview) -> Void
  let onOpenFile: (AgentFileReference) -> Void
  let top: SessionHeaderStyle.Resolved.TranscriptTop
  /// Server Flow: the server dropped; Working holds still.
  var holdsWorking = false
  @State private var projectionCache = ProjectionCache()

  /// What the transcript draws, rebuilt only as far as its inputs changed.
  /// A streamed batch changes the last row; with `itemsRevision` the cache
  /// knows every row above it is unchanged without comparing them, so a
  /// batch costs the window's rows, not every loaded row.
  @MainActor
  final class ProjectionCache {
    nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor

    /// Every loaded row, with the revision that names them up to the last
    /// (`SessionFeature.State.itemsRevision`); without one, the rows
    /// themselves are compared.
    struct Rows {
      var items: [OpenCodeTranscriptItem]
      var revision: UInt64?

      /// Every row but the last is the same as `other`'s.
      func prefixMatches(_ other: Rows) -> Bool {
        guard items.count == other.items.count else { return false }
        guard items.count > 1 else { return true }
        if let revision, revision == other.revision { return true }
        TranscriptScan.record(items.count - 1)
        return items[..<(items.count - 1)] == other.items[..<(other.items.count - 1)]
      }

      /// The same to the time stamps, which read only IDs.
      func stampsMatch(_ other: Rows) -> Bool {
        prefixMatches(other) && items.last?.id == other.items.last?.id
          && items.last.flatMap(TranscriptEntry.promptID(for:)) == other.items.last.flatMap(TranscriptEntry.promptID(for:))
      }
    }

    struct WindowInputs: Equatable {
      var visibleLimit: Int
      var browsingWindowStartID: String?
      var revertMessageID: String?
    }

    struct StructuralInputs: Equatable {
      var showsWorking: Bool
      var failedFinale: Bool
      var itemsRevision: UInt64?
      var allItemsCount: Int
      /// All the entries read from rows outside the window.
      var sessionStartModels: Set<String>
      var models: [OpenCodeModel]
      var visibleItems: [OpenCodeTranscriptItem]

      static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.showsWorking == rhs.showsWorking,
              lhs.failedFinale == rhs.failedFinale,
              lhs.visibleItems.count == rhs.visibleItems.count,
              lhs.sessionStartModels == rhs.sessionStartModels,
              lhs.models == rhs.models
        else { return false }
        if let lRev = lhs.itemsRevision,
           lRev == rhs.itemsRevision,
           lhs.allItemsCount == rhs.allItemsCount,
           lhs.visibleItems.first?.id == rhs.visibleItems.first?.id,
           lhs.visibleItems.last == rhs.visibleItems.last {
          return true
        }
        return lhs.visibleItems == rhs.visibleItems
      }
    }

    struct StampInputs: Equatable {
      var sentNow: Bool?
      /// `now`, as finely as the stamps can tell it apart (`clock(_:lastPromptUntimed:)`).
      var clock: Int64
      /// The last prompt has no time of its own, so it may read as sent now.
      var lastPromptUntimed: Bool
      var calendarID: Calendar.Identifier
      var timeZoneID: String
      var localeID: String

      /// Stamps show minutes and turn Today into Yesterday at midnight, a
      /// minute's start, so the minute tells them apart; but a last prompt
      /// with no time may read as sent now, so then the second does.
      static func clock(_ now: Date, lastPromptUntimed: Bool) -> Int64 {
        let seconds = Int64(now.timeIntervalSince1970.rounded(.down))
        return lastPromptUntimed ? seconds : seconds / 60
      }

      static func lastPromptUntimed(in items: [OpenCodeTranscriptItem], now: Date) -> Bool {
        guard let last = items.last(where: { TranscriptEntry.promptID(for: $0) != nil }),
              let prompt = TranscriptEntry.promptID(for: last) else { return false }
        return TranscriptTimeStamps.date(ofID: prompt, now: now) == nil
      }
    }

    struct FinalInputs: Equatable {
      var structuralGeneration: Int
      var stamps: [String: String]
      var newMessages: NewMessagesMark?
    }

    private var windowInputs: WindowInputs?
    private var windowRows: Rows?
    private var visibleItems: [OpenCodeTranscriptItem] = []
    private var structuralInputs: StructuralInputs?
    private var structuralEntries: [TranscriptEntry] = []
    private var structuralGeneration = 0
    private var stampInputs: StampInputs?
    private var stampRows: Rows?
    private var stamps: [String: String] = [:]
    private var finalInputs: FinalInputs?
    private var entries: [TranscriptEntry] = []
    private var newMessages: NewMessagesPlacement?
#if DEBUG
    /// How often each stage rebuilt, for tests that count the work.
    private(set) var windowBuilds = 0
    private(set) var entryBuilds = 0
    private(set) var stampBuilds = 0
#endif

    func resolveVisibleItems(
      items: [OpenCodeTranscriptItem],
      revision: UInt64? = nil,
      visibleLimit: Int,
      browsingWindowStartID: String?,
      revertMessageID: String?,
      compute: () -> [OpenCodeTranscriptItem]
    ) -> [OpenCodeTranscriptItem] {
      let inputs = WindowInputs(
        visibleLimit: visibleLimit,
        browsingWindowStartID: browsingWindowStartID,
        revertMessageID: revertMessageID
      )
      let rows = Rows(items: items, revision: revision)
      if inputs == windowInputs, let prev = windowRows, rows.prefixMatches(prev) {
        windowRows = rows
        guard let last = items.last, last != prev.items.last else { return visibleItems }
        // Only the last row changed: when it's the window's, so is the window.
        if revertMessageID == nil, last.id == prev.items.last?.id, visibleItems.last?.id == last.id {
          visibleItems[visibleItems.count - 1] = last
          return visibleItems
        }
      }
      // Single tail append (e.g. optimistic user message on Send) while showing from index 0
      // or keeping the same rendered start after `retainRenderedWindowStart` grew `visibleLimit` by 1.
      if revertMessageID == nil,
         browsingWindowStartID == nil,
         let prevInputs = windowInputs,
         prevInputs.revertMessageID == nil,
         prevInputs.browsingWindowStartID == nil,
         let prev = windowRows,
         items.count == prev.items.count + 1,
         let appended = items.last {
        let sameFullWindow = inputs.visibleLimit == prevInputs.visibleLimit
          && visibleItems.count == prev.items.count
          && items.count <= inputs.visibleLimit
        let retainedStartOnUserAppend: Bool = {
          guard inputs.visibleLimit == prevInputs.visibleLimit + 1,
                !visibleItems.isEmpty,
                case .userText = appended else { return false }
          let newPrompt = TranscriptEntry.promptID(for: appended) ?? appended.id
          return TranscriptEntry.promptID(for: visibleItems[0]) != newPrompt
        }()
        if (sameFullWindow || retainedStartOnUserAppend),
           items[..<prev.items.count] == prev.items[...] {
          windowInputs = inputs
          windowRows = rows
          visibleItems.append(appended)
          return visibleItems
        }
      }
      windowInputs = inputs
      windowRows = rows
      visibleItems = compute()
#if DEBUG
      windowBuilds += 1
#endif
      return visibleItems
    }

    func resolveEntries(
      visibleItems: [OpenCodeTranscriptItem],
      allItems: [OpenCodeTranscriptItem],
      revision: UInt64? = nil,
      showsWorking: Bool,
      failedFinale: Bool,
      models: [OpenCodeModel],
      sentNow: Bool?,
      mark: NewMessagesMark?,
      now: Date = Date(),
      calendar: Calendar = .current,
      locale: Locale = .current
    ) -> (entries: [TranscriptEntry], newMessages: NewMessagesPlacement?) {
      let rows = Rows(items: allItems, revision: revision)
      // The stamps read IDs alone, so they hold while only the last row's
      // content streams; the minute or second may still have moved on.
      let sameStampRows = stampRows.map(rows.stampsMatch) ?? false
      let lastPromptUntimed = (sameStampRows ? stampInputs?.lastPromptUntimed : nil)
        ?? StampInputs.lastPromptUntimed(in: allItems, now: now)
      let stampKey = StampInputs(
        sentNow: sentNow,
        clock: StampInputs.clock(now, lastPromptUntimed: lastPromptUntimed),
        lastPromptUntimed: lastPromptUntimed,
        calendarID: calendar.identifier,
        timeZoneID: calendar.timeZone.identifier,
        localeID: locale.identifier
      )
      let stampsHold = sameStampRows && stampKey == stampInputs
      // A reply streaming into the last row: that entry alone changes.
      if showsWorking, !failedFinale, stampsHold,
         let prevStructural = structuralInputs,
         let prevFinal = finalInputs,
         prevStructural.showsWorking == showsWorking,
         prevStructural.failedFinale == failedFinale,
         prevStructural.models == models,
         prevFinal.newMessages == mark,
         !visibleItems.isEmpty,
         visibleItems.count == prevStructural.visibleItems.count,
         !structuralEntries.isEmpty,
         !entries.isEmpty {
        let vLast = visibleItems.count - 1
        if case let .assistantMarkdown(newID, _, _) = visibleItems[vLast],
           case let .assistantMarkdown(oldID, _, _) = prevStructural.visibleItems[vLast],
           newID == oldID,
           allItems.last?.id == newID,
           case let .single(.assistantMarkdown(sID, _, _)) = structuralEntries[structuralEntries.count - 1],
           sID == newID,
           case let .single(.assistantMarkdown(eID, _, _)) = entries[entries.count - 1],
           eID == newID,
           visibleItems[..<vLast] == prevStructural.visibleItems[..<vLast] {
          stampRows = rows
          if visibleItems[vLast] != prevStructural.visibleItems[vLast] {
            let updatedEntry = TranscriptEntry.single(visibleItems[vLast])
            structuralInputs?.visibleItems = visibleItems
            structuralEntries[structuralEntries.count - 1] = updatedEntry
            structuralGeneration &+= 1
            finalInputs?.structuralGeneration = structuralGeneration
            entries[entries.count - 1] = updatedEntry
          }
          return (entries, newMessages)
        }
      }
      let sessionStartModels = TranscriptEntry.sessionStartModelIDs(in: allItems)
      // Single user-message tail append (optimistic Send tap): when the previous
      // turn was already closed (`!prev.showsWorking`, so `.replyEnd` and trailing
      // `.modelSwitch` endings are final) or ended in a user group while staying running,
      // append the new `.userGroup` without rebuilding every earlier entry.
      if !failedFinale,
         let prevStructural = structuralInputs,
         !prevStructural.failedFinale,
         prevStructural.models == models,
         prevStructural.sessionStartModels == sessionStartModels,
         !prevStructural.visibleItems.isEmpty,
         visibleItems.count == prevStructural.visibleItems.count + 1,
         let appended = visibleItems.last,
         case .userText = appended {
        let canAppendStructurally: Bool = if !prevStructural.showsWorking {
          true
        } else if showsWorking, case .userGroup? = structuralEntries.last {
          true
        } else {
          false
        }
        let newPromptID = TranscriptEntry.promptID(for: appended) ?? appended.id
        let previousEffectivePromptID = prevStructural.visibleItems.last(where: {
          switch $0 {
          case .sendFailure, .runRetry: false
          default: true
          }
        }).flatMap(TranscriptEntry.promptID(for:))
        if canAppendStructurally,
           previousEffectivePromptID != newPromptID,
           visibleItems[..<prevStructural.visibleItems.count] == prevStructural.visibleItems[...] {
          let startsTurn = if case .userGroup? = structuralEntries.last { false } else { true }
          let appendedEntry = TranscriptEntry.userGroup(id: appended.id, items: [appended], startsTurn: startsTurn)
          structuralEntries.append(appendedEntry)
          structuralInputs = StructuralInputs(
            showsWorking: showsWorking,
            failedFinale: failedFinale,
            itemsRevision: revision,
            allItemsCount: allItems.count,
            sessionStartModels: sessionStartModels,
            models: models,
            visibleItems: visibleItems
          )
          structuralGeneration &+= 1
          let previousStamps = stamps
          stampRows = rows
          if !stampsHold {
            stampInputs = stampKey
            stamps = TranscriptTimeStamps.stamps(
              in: allItems,
              sentNow: sentNow,
              now: now,
              calendar: calendar,
              locale: locale
            )
#if DEBUG
            stampBuilds += 1
#endif
          }
          if mark == nil,
             finalInputs?.newMessages == nil,
             stamps.count == previousStamps.count
               || (stamps.count == previousStamps.count + 1 && stamps[newPromptID] != nil),
             previousStamps.allSatisfy({ stamps[$0.key] == $0.value }) {
            if let stampText = stamps[newPromptID] {
              entries.append(.single(.info(id: TranscriptTimeStamps.prefix + newPromptID, text: stampText)))
            }
            entries.append(appendedEntry)
            finalInputs = FinalInputs(
              structuralGeneration: structuralGeneration,
              stamps: stamps,
              newMessages: mark
            )
            return (entries, nil)
          }
          finalInputs = FinalInputs(
            structuralGeneration: structuralGeneration,
            stamps: stamps,
            newMessages: mark
          )
          let built = TranscriptTimeStamps.inserting(stamps, into: structuralEntries)
          entries = built
          newMessages = NewMessagesPlacement.resolve(mark, items: visibleItems, entries: built)
          return (entries, newMessages)
        }
      }
      let structural = StructuralInputs(
        showsWorking: showsWorking,
        failedFinale: failedFinale,
        itemsRevision: revision,
        allItemsCount: allItems.count,
        sessionStartModels: sessionStartModels,
        models: models,
        visibleItems: visibleItems
      )
      if structural != structuralInputs {
        structuralInputs = structural
        let items = failedFinale ? SessionTranscriptView.withoutTurnRunError(visibleItems) : visibleItems
        structuralEntries = TranscriptEntry.build(
          from: items,
          isRunning: showsWorking,
          models: models,
          sessionStartModels: structural.sessionStartModels
        )
        structuralGeneration &+= 1
#if DEBUG
        entryBuilds += 1
#endif
      }
      stampRows = rows
      if !stampsHold {
        stampInputs = stampKey
        stamps = TranscriptTimeStamps.stamps(
          in: allItems,
          sentNow: sentNow,
          now: now,
          calendar: calendar,
          locale: locale
        )
#if DEBUG
        stampBuilds += 1
#endif
      }
      let finalKey = FinalInputs(
        structuralGeneration: structuralGeneration,
        stamps: stamps,
        newMessages: mark
      )
      if finalKey != finalInputs {
        finalInputs = finalKey
        let built = TranscriptTimeStamps.inserting(stamps, into: structuralEntries)
        entries = built
        newMessages = NewMessagesPlacement.resolve(mark, items: visibleItems, entries: built)
      }
      return (entries, newMessages)
    }
  }

  func configuration(
    using cache: ProjectionCache? = nil,
    at now: TimeInterval = AnimationTimeScale.shared.referenceNow(),
    calendar: Calendar = .current,
    locale: Locale = .current
  ) -> TranscriptListViewController.Configuration {
    let cache = cache ?? projectionCache
    let revision = store.itemsRevision.value
    let visibleItems = cache.resolveVisibleItems(
      items: store.items,
      revision: revision,
      visibleLimit: store.visibleLimit,
      browsingWindowStartID: store.browsingWindowStartID,
      revertMessageID: store.session?.revertMessageID,
      compute: { store.visibleItems }
    )
    let working = workingActivity(at: now, visibleItems: visibleItems)
    // The finale holds the transcript as it was running, so Working leaves
    // and the reply's end arrives together, as they do without it.
    let showsWorking = working != nil
    let isFailedFinale = working?.phase == WorkingActivity.Phase.failed
    let sentNow: Bool? = store.isDraft || store.draftBecameSessionID != nil ? true : nil
    let (entries, newMessages) = cache.resolveEntries(
      visibleItems: visibleItems,
      allItems: store.items,
      revision: revision,
      showsWorking: showsWorking,
      failedFinale: isFailedFinale,
      models: store.models,
      sentNow: sentNow,
      mark: store.newMessages,
      now: Date(timeIntervalSinceReferenceDate: now),
      calendar: calendar,
      locale: locale
    )
    let queuedRows = store.queuedInputs.isEmpty ? [] : store.queuedInputRows
    let actionableErrorID = store.actionableRunErrorID
    return .init(
      server: store.server,
      sessionID: store.session?.id,
      transcriptIdentity: store.transcriptIdentity,
      directory: store.session?.directory,
      historyGeneration: store.historyGeneration,
      entries: entries,
      hasEarlierItems: store.hasEarlierItems,
      isLoadingEarlier: store.isLoadingEarlier,
      earlierHistoryError: store.earlierHistoryError,
      isLoading: store.isTranscriptLoading,
      showsEmptyState: store.showsEmptyState,
      isRunning: showsWorking,
      hasPendingRequests: store.hasPendingRequests,
      working: working,
      actionableRunErrorID: actionableErrorID,
      actionableRunErrorActions: actionableErrorID == nil ? [] : store.actionableRunErrorActions,
      subagents: store.transcriptSubagents,
      sessionLinks: store.sessionLinks,
      isDraft: store.isDraft,
      // Steering messages land at the next step, so they sit in the
      // transcript as dim bubbles; queued ones wait in the pill.
      queuedInputs: queuedRows.isEmpty ? [] : queuedRows.filter { !$0.waitsInQueuedPill },
      failedSends: store.failedSends.isEmpty
        ? [:]
        : Dictionary(store.failedSends.map { failed in
          (failed.id, TranscriptSendFailure(
            reason: failed.reason,
            moveTo: failed.isFolderGone ? store.missingFolderMoveTarget?.name : nil,
            // The whole session is moving: every row whose folder is gone waits.
            isMoving: failed.isFolderGone && store.movingFailedSendID != nil
          ))
        }, uniquingKeysWith: { first, _ in first }),
      deliveryNotes: store.failedSends.isEmpty ? [:] : store.deliveryNotes.mapValues(\.label),
      queuedPillTexts: queuedRows.isEmpty
        ? [:]
        : Dictionary(
          queuedRows.filter(\.waitsInQueuedPill).map { ($0.id, TranscriptUserMessage(queued: $0)?.displayText ?? $0.text) },
          uniquingKeysWith: { first, _ in first }
        ),
      sentItemID: store.lastSentItemID,
      sendGeneration: store.sendGeneration,
      newMessages: newMessages,
      snapshotRevision: store.perfSnapshotRevision
    )
  }

  var body: some View {
    let config = configuration()
    GeometryReader { _ in
      TranscriptListHost(
        configuration: config,
        scrollEdgeBridge: scrollEdgeBridge,
        top: top,
        dismissKeyboard: dismissKeyboard,
        onPreviewImage: onPreviewImage,
        onOpenFile: onOpenFile,
        send: { store.send($0) }
      )
      // The list runs under the composer and the keyboard, and its height
      // never changes: both are its bottom content inset, which it moves in
      // the keyboard's own animation. Its safe area keeps just the
      // home-indicator inset. It always runs under the status bar, so the
      // header backdrop fades content out rather than the screen clipping it.
      .ignoresSafeArea(.all, edges: [.top, .bottom])
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    // Starting Up and the finale end on time, and a remount never replays them.
    .task(id: timedRunEvent) {
      guard let event = timedRunEvent else { return }
      let now = AnimationTimeScale.shared.referenceNow()
      let remaining = event.duration - (now - scrollEdgeBridge.workingRunTime(token(event.id), now: now))
      if remaining > 0 {
        try? await Task.sleep(for: .seconds(AnimationTimeScale.shared.wallSeconds(forVirtual: remaining)))
      }
      guard !Task.isCancelled else { return }
      store.send(.workingRunElapsed(event.id))
    }
#if DEBUG
    .overlay(alignment: .bottomTrailing) {
      if AgentActivityLab.shared.showsPreview {
        AgentActivityGlyph(source: .lab, size: 120)
          .padding(24)
          .background(Color(.systemBackground), in: .rect(cornerRadius: 28))
          .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(Color(.separator), lineWidth: 0.5) }
          .padding(.trailing, 20)
          .padding(.bottom, 16)
          .allowsHitTesting(false)
      }
    }
#endif
  }

  private func token(_ id: Int) -> String { WorkingRun.token(navigationID: store.navigationID, id: id) }

  private struct TimedRunEvent: Equatable {
    var navigationID: Int
    var id: Int
    var duration: TimeInterval
  }

  private var timedRunEvent: TimedRunEvent? {
    let run = store.workingRun
    if let finale = run.finale {
      return TimedRunEvent(navigationID: store.navigationID, id: finale.id, duration: finale.duration)
    }
    guard store.isRunning else { return nil }
    return run.startID.map { TimedRunEvent(navigationID: store.navigationID, id: $0, duration: WorkingActivity.startup) }
  }

  /// The Working line's orb, or nil when the line isn't shown: while the
  /// session runs, and for its finale's flash after.
  private func workingActivity(at now: TimeInterval, visibleItems: [OpenCodeTranscriptItem]) -> WorkingActivity? {
    let run = store.workingRun
    let key = store.workingOrbKey
    let running = store.isRunning ? WorkingActivity(
      phase: store.isInterrupting ? .stopping : .running,
      startedAt: run.startID.map { scrollEdgeBridge.workingRunTime(token($0), now: now) },
      needsInput: store.hasPendingRequests,
      key: key,
      retry: WorkingActivity.retry(in: visibleItems),
      isHeld: holdsWorking
    ) : nil
    // The flash plays on through events that trail the run's end.
    let started = run.finale.map { scrollEdgeBridge.workingRunTime(token($0.id), now: now) }
    guard let finale = run.finale, let started, now - started < finale.duration else { return running }
    // Waiting on the settlement read: the line stays as it was.
    if finale.kind == .pending { return running ?? WorkingActivity(phase: .running, key: key) }
    // A run's error can land a moment after its end.
    let live = WorkingRun.outcome(of: visibleItems)
    if live == .interrupted { return running }
    // The line ends in the reply's copy button when the turn has reply text.
    let failed = finale.kind == .failed || live == .failed
    // A failed run's line fades instead: its error line arrives in its place,
    // with the copy button below it.
    let replyEnds: Bool = if !failed, case .replyEnd = TranscriptEntry.build(from: visibleItems, isRunning: false).last { true } else { false }
    return WorkingActivity(
      phase: failed ? .failed : .done,
      key: key,
      finaleStartedAt: started,
      handsOffToCopy: replyEnds,
      finaleDuration: finale.finaleDuration,
      handoffDuration: finale.handoffDuration
    )
  }

#if DEBUG
  nonisolated static func buildEntries(
    visibleItems: [OpenCodeTranscriptItem],
    allItems: [OpenCodeTranscriptItem],
    isRunning: Bool,
    failedFinale: Bool = false,
    models: [OpenCodeModel] = [],
    sentNow: Bool? = nil
  ) -> [TranscriptEntry] {
    // While the Working line plays Failed, it is the failure: the run's
    // error line takes its place once the flash has played.
    let items = failedFinale ? withoutTurnRunError(visibleItems) : visibleItems
    let built = TranscriptEntry.build(
      from: items, isRunning: isRunning, models: models,
      sessionStartModels: TranscriptEntry.sessionStartModelIDs(in: allItems)
    )
    // Times read from every loaded message, so the window's first one is
    // dated against the messages before it. A new session's sends count as
    // sent now until their replies carry a time.
    let stamps = TranscriptTimeStamps.stamps(
      in: allItems,
      sentNow: sentNow
    )
    return TranscriptTimeStamps.inserting(stamps, into: built)
  }
#endif

  /// The last turn's items without its run error.
  nonisolated static func withoutTurnRunError(_ items: [OpenCodeTranscriptItem]) -> [OpenCodeTranscriptItem] {
    let start = items.lastIndex { item in
      switch item {
      case .userText, .userImages, .userFiles: true
      default: false
      }
    }.map { $0 + 1 } ?? items.startIndex
    return Array(items[..<start]) + items[start...].filter { if case .runError = $0 { false } else { true } }
  }
}

/// Observes `scrollEdgeBridge.composerHeight` and `scrollEdgeBridge.jumpRequest`
/// so geometry/jump updates never re-evaluate `SessionView` or `SessionTranscriptView`.
private struct TranscriptListHost: View {
  let configuration: TranscriptListViewController.Configuration
  let scrollEdgeBridge: SessionScrollEdgeBridge
  let top: SessionHeaderStyle.Resolved.TranscriptTop
  let dismissKeyboard: () -> Void
  let onPreviewImage: (TranscriptImagePreview) -> Void
  let onOpenFile: (AgentFileReference) -> Void
  let send: (SessionFeature.Action) -> Void

  var body: some View {
    TranscriptListView(
      configuration: configuration,
      jumpRequest: scrollEdgeBridge.jumpRequest,
      composerHeight: scrollEdgeBridge.composerHeight,
      scrollEdgeBridge: scrollEdgeBridge,
      top: top,
      dismissKeyboard: dismissKeyboard,
      onPreviewImage: onPreviewImage,
      onOpenFile: onOpenFile,
      send: send,
      layoutTuning: TranscriptTunables.layoutSnapshot()
    )
  }
}

// MARK: - Shared pieces

/// Decodes image data once and caches the result; `UIImage(data:)` in a
/// ForEach body would otherwise re-decode on every render.
struct CachedImage: View {
  let id: String
  let data: Data
  var mediaHash: String? = nil
  var name: String? = nil
  var isUnavailable = false
  var server: OpenCodeServer? = nil
  var compact = false
  @State private var loadedImage: UIImage?
  @State private var retryState = MediaAttachmentRetryState()

  private var resolvedUnavailable: Bool {
    isUnavailable
      || retryState.failure == .unavailable
      || MediaReferenceResolver.isUnavailable(
        .init(id: id, data: data, mediaHash: mediaHash, isUnavailable: isUnavailable),
        server: server
      )
  }

  var body: some View {
    if resolvedUnavailable {
      MediaAttachmentUnavailableView(name: name, compact: compact)
    } else if let image = loadedImage ?? MediaReferenceResolver.thumbnail(id: id, data: data, mediaHash: mediaHash) {
      Image(uiImage: image)
        .resizable()
        .scaledToFill()
    } else if retryState.isTransientFailure {
      MediaAttachmentUnavailableView(name: name, compact: compact, onRetry: { retryState.retry() }, isTransientFailure: true)
    } else if let mediaHash, let server {
      Color(.secondarySystemBackground)
        .overlay { ProgressView().controlSize(.small) }
        .task(id: "\(server.persistenceID)|\(mediaHash)#\(retryState.attempt)") {
          retryState.beginLoad()
          let attachment = OpenCodeImageAttachment(id: id, data: data, mediaHash: mediaHash, name: name, isUnavailable: isUnavailable)
          let result = await MediaReferenceResolver.loadImage(server: server, attachment: attachment)
          guard !Task.isCancelled else { return }
          switch result {
          case let .success(image):
            loadedImage = image
          case let .failure(reason):
            retryState.failure = reason
          }
        }
    }
  }

  nonisolated static func cacheKey(id: String, mediaHash: String?) -> String {
    mediaHash.map { "media:" + $0 } ?? ("attachment:" + id)
  }

  /// The original, for the viewer, Save and Share; rows show
  /// `MediaReferenceResolver.thumbnail`.
  nonisolated static func decoded(id: String, data: Data, mediaHash: String? = nil) -> UIImage? {
    @Dependency(\.transcriptImageCache) var cache
    let key = cacheKey(id: id, mediaHash: mediaHash)
    if let hit = cache.image(forKey: key) { return hit }
    let resolved = data.isEmpty ? MediaReferenceResolver.cachedData(mediaHash) : data
    guard let resolved, !resolved.isEmpty, let image = UIImage(data: resolved) else { return nil }
    cache.insert(image, forKey: key)
    return image
  }
}

/// What keeps a transcript's list: its visit and session (see `transcriptIdentity`).
nonisolated struct TranscriptIdentity: Hashable, Sendable {
  var serverID: String
  var visit: Int
  var sessionID: String?
}

extension SessionFeature.State {
  var transcriptIdentity: TranscriptIdentity {
    let continuesDraft = session != nil && session?.id == draftBecameSessionID
    return (session == nil || continuesDraft)
      ? TranscriptIdentity(serverID: server.persistenceID, visit: visit, sessionID: nil)
      : TranscriptIdentity(serverID: server.persistenceID, visit: 0, sessionID: session?.id)
  }
}

struct SyncingSessionTitle: View {
  let title: String
  let isSyncing: Bool
  let isLastKnown: Bool
  /// False on the frame a session switched in place first shows: its title
  /// swaps without a transition.
  var animates = true
  @Environment(\.accessibilityReduceMotion) var reducedMotion

  var body: some View {
    // A new title replaces the old one word-softly: the old drifts up and
    // blurs out, the new rises in.
    Text(title)
      .font(HeaderBlurTunables.titleFont.value.font.weight(.bold))
      .lineLimit(1)
      .truncationMode(.tail)
      .foregroundStyle(isLastKnown && !isSyncing ? .secondary : .primary)
      .titleBreathing(isSyncing)
      .id(title)
      .transition(.titleRoll(reduceMotion: reducedMotion))
      .animation(animates ? Motion.swap.animation(reduceMotion: reducedMotion) : nil, value: title)
  }
}

/// The session's run status: the status orb, then “Working” (or “Needs your
/// input”) as still text, since the orb carries the motion.
struct WorkingIndicator: View {
  var activity = WorkingActivity()
  @Environment(\.dynamicTypeSize) var dynamicTypeSize
  /// The subagent cards' orb, scaled with the body text it leads.
  @ScaledMetric(relativeTo: .body) private var orbSize: CGFloat = 18
  /// Body's cap height: the orb centres on the capitals, not the line box.
  @ScaledMetric(relativeTo: .body) private var capHeight: CGFloat = 12
  @ScaledMetric(relativeTo: .body) var spacing: CGFloat = 8

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: spacing) {
      AgentActivityGlyph(source: .session(activity), size: orbSize, isPaused: activity.phase == .stopping || activity.isHeld)
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capHeight / 2 }
        .accessibilityHidden(true)
      if activity.retry != nil, activity.phase == .running, !activity.needsInput {
        // The server's retry counts down once a second.
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(activity.title(at: context.date))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
      } else {
        Text(activity.title)
          .foregroundStyle(.secondary)
      }
    }
    // The size of the Used N rows around it, a step heavier so it reads as live.
    // VoiceOver finds the text alone, on its own frame: the orb's glow spills
    // past the line's.
    .font(TranscriptMetrics.metaFont(weight: .medium, dynamicTypeSize: dynamicTypeSize))
  }
}

/// The transcript's Working line. It lays out as the reply's end does (the
/// copy glyph's slot between the reply end's insets), so the two rows are
/// one height and the handoff moves nothing: after the Done or Failed flash
/// the indicator blurs and shrinks into the copy glyph's centre while the
/// glyph sharpens in where the reply's copy button then takes over.
struct WorkingLineRow: View {
  var activity: WorkingActivity
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.scenePhase) var scenePhase
  @Environment(\.transcriptTimelineGate) private var timelineGate

  var body: some View {
    let hostPaused = timelineGate?.isPaused ?? (scenePhase != .active)
    // One timeline throughout, so the indicator keeps its identity (and its
    // orb its pose) when the finale starts it.
    TimelineView(.animation(paused: activity.finaleStartedAt == nil || hostPaused)) { context in
      let now = AnimationTimeScale.shared.referenceNow(at: context.date.timeIntervalSinceReferenceDate)
      let pose = WorkingHandoffPose(
        progress: activity.handoff(at: now), handsOffToCopy: activity.handsOffToCopy, reduceMotion: reduceMotion
      )
#if DEBUG
      let _ = WorkingHandoffTrace.shared.observe(pose, finale: activity.finaleStartedAt)
#endif
      line(pose)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.top, TranscriptMetrics.flowHalf)
    .padding(.bottom, TranscriptMetrics.turnHalf)
  }

  private func line(_ pose: WorkingHandoffPose) -> some View {
    ReplyCopyGlyph()
      .opacity(pose.copyOpacity)
      .blur(radius: pose.copyBlur)
      .scaleEffect(pose.copyScale)
      .accessibilityHidden(true)
      .padding(.leading, ReplyCopyGlyph.leading)
      .overlay(alignment: .leading) {
        // Shrinks about the copy glyph's centre, 9 pt in, where the orb sits.
        let scale = pose.indicatorScale
        WorkingIndicator(activity: activity)
          .fixedSize()
          .blur(radius: pose.indicatorBlur)
          .scaleEffect(scale, anchor: .leading)
          .offset(x: Self.copyCentre * (1 - scale))
          .opacity(pose.indicatorOpacity)
      }
  }

  /// The copy glyph's centre from the text edge (its 44 pt slot starts 13 pt out).
  static let copyCentre: CGFloat = 22 + ReplyCopyGlyph.leading
}
