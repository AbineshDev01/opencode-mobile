import ComposableArchitecture
import Foundation

extension SessionFeature {
  nonisolated enum CancelID: Hashable, Sendable { case universalLink, models, requests, inbox, inboxFetch, promptEcho, requestsRetry, requestsChanged, freshness, watchdog, earlierHistory, familyRefresh, shells, jobs, revert, interrupt(Int), interruptSettle(Int), runEndCheck(Int), strandedSteer(Int), viewReceipt, resyncDelay, resyncMinimum, voiceExit, voiceViewing, autocompleteCatalog, autocompleteCommands, autocompleteFiles, autocompleteSessions, autocompleteAutoRun, autocompleteCommand, autocompleteCommandWait, agents, missingFolderMove, windowReset }

  typealias BodyCache = ReducerBodyCache<State, Action, Void>

  private struct SessionWatchedValues {
    var answerContext: State.AnswerContext
    var composingRetiresStarterPrompts: Bool
    var persistedComposerWatch: PersistedComposerWatch
    var persistedSessionWatch: PersistedSessionWatch
    var voiceAdmittedPromptIDs: [String]
    var voiceTargetPendingRequests: Bool?
    var voiceCompaction: VoiceFeature.State.CompactionMark?
    var voiceViewing: VoiceViewingPage??
    var sendModel: OpenCodeModelRef?
    var voiceSessionName: VoiceSessionName

    init(_ state: inout State) {
      answerContext = state.answerContext
      composingRetiresStarterPrompts = state.composingRetiresStarterPrompts
      persistedComposerWatch = state.persistedComposerWatch
      persistedSessionWatch = state.persistedSessionWatch
      voiceAdmittedPromptIDs = state.voice?.admittedPromptIDs ?? []
      voiceTargetPendingRequests = Self.makeVoiceTargetPendingRequests(&state)
      voiceCompaction = state.voiceCompaction
      voiceViewing = Self.makeVoiceViewing(&state)
      sendModel = state.sendModel
      voiceSessionName = VoiceSessionName(sessionID: state.voice?.target.sessionID, title: state.voice?.sessionTitle)
    }

    static func makeVoiceTargetPendingRequests(_ state: inout State) -> Bool? {
      guard let voice = state.voice, voice.target.sessionID == state.session?.id else { return nil }
      return state.hasPendingRequests
    }

    static func makeVoiceViewing(_ state: inout State) -> VoiceViewingPage?? {
      guard let voice = state.voice, voice.target.sessionID == state.session?.id else { return nil }
      return .some(state.browser.viewing)
    }
  }

  private struct StreamWatchedValues {
    var runWorkGeneration: Int
    var workingRunSignal: WorkingRun.Signal
    var queuedPickDue: OpenCodeModelRef?
    var queuedAgentPickDue: String?
    var timedReadCadence: State.TimedReadCadence

    init(_ state: inout State) {
      runWorkGeneration = state.runWorkGeneration
      workingRunSignal = state.workingRunSignal
      queuedPickDue = state.queuedPickDue
      queuedAgentPickDue = state.queuedAgentPickDue
      timedReadCadence = state.timedReadCadence
    }
  }

  private enum SessionCoreRoute { case drop, stream, core }

  @ReducerBuilder<State, Action>
  private func sessionReducers(stream: Reduce<State, Action>) -> some Reducer<State, Action> {
    let browser = BrowserFeature()
    let dictation = DictationFeature()
    let requestDock = RequestDockFeature()
    let composerAttachments = ComposerAttachmentsFeature()
    let core = coreChain(stream: stream)
    BindingReducer()

    Scope(\.browser, action: \.browser) {
      browser
    }

    Scope(\.dictation, action: \.dictation) {
      dictation
    }

    Scope(\.requestDock, action: \.requestDock) {
      requestDock
    }

    Scope(\.composerAttachments, action: \.composerAttachments) {
      composerAttachments
    }

    Reduce { state, action in
      switch Self.routeSessionCore(&state, action) {
      case .drop:
        return .none
      case .stream:
        return stream._reduce(into: &state, action: action)
      case .core:
        return core._reduce(into: &state, action: action)
      }
    }
  }

  @inline(never)
  private static func routeSessionCore(_ state: inout State, _ action: Action) -> SessionCoreRoute {
    switch action {
    case .shellOutput where state.shellOutput == nil,
         .sessionSheet where state.sessionSheet == nil,
         .folderBrowser where state.folderBrowser == nil,
         .sessionMedia where state.sessionMedia == nil,
         .voice where state.voice == nil:
      .drop
    // Composer keystrokes and caret updates never present or dismiss child
    // sheets/calls, so they skip `coreChain`'s five nested `.ifLet` frames.
    case .autocomplete, .binding(\.draft):
      .stream
    default:
      .core
    }
  }

  var builtBody: some Reducer<State, Action> {
    let stream = streamChain
    let full = fullBody(stream: stream)
    return Reduce { state, action in
      if Self.isFastSessionStreamAction(action) {
        return stream._reduce(into: &state, action: action)
      }
      return full._reduce(into: &state, action: action)
    }
  }

  @inline(never)
  private static func isFastSessionStreamAction(_ action: Action) -> Bool {
    switch action {
    case .contentBatch, .familyRunStateChanged:
      true
    default:
      false
    }
  }

  private func fullBody(stream: Reduce<State, Action>) -> Reduce<State, Action> {
    // One flat post-reduce pass over Session's outer watches keeps stack depth
    // minimal on a phone's 1 MB main-thread stack instead of 10 nested wrappers.
    let reducers = CombineReducers { sessionReducers(stream: stream) }.boxed()
    return Reduce { state, action in
      let old = Self.makeSessionWatches(&state)
      let effect = reducers._reduce(into: &state, action: action)
      return .merge(effect, applySessionWatches(from: old, into: &state))
    }
  }

  @inline(never)
  private static func makeSessionWatches(_ state: inout State) -> ReducerWatchBox<SessionWatchedValues> {
    ReducerWatchBox(SessionWatchedValues(&state))
  }

  @inline(never)
  private func applySessionWatches(from oldBox: ReducerWatchBox<SessionWatchedValues>, into state: inout State) -> Effect<Action> {
    let old = oldBox.value
    var effects: [Effect<Action>] = []
    applySessionComposerWatches(from: old, into: &state, effects: &effects)
    applySessionVoiceWatches(from: old, into: &state, effects: &effects)
    return effects.isEmpty ? .none : .merge(effects)
  }

  private func applySessionComposerWatches(
    from old: SessionWatchedValues,
    into state: inout State,
    effects: inout [Effect<Action>]
  ) {
    // A pending request takes the composer as its answer and gives it back
    // as it was (D-31 B); paging or switching requests moves the bar's words.
    if old.answerContext != state.answerContext {
      effects.append(reconcileAnswering(from: old.answerContext, in: &state))
    }
    if old.composingRetiresStarterPrompts != state.composingRetiresStarterPrompts,
       state.composingRetiresStarterPrompts {
      state.starterPrompts = []
    }
    if old.persistedComposerWatch != state.persistedComposerWatch {
      effects.append(reconcilePersistedComposer(from: old.persistedComposerWatch, in: &state))
    }
    if old.persistedSessionWatch != state.persistedSessionWatch {
      effects.append(reconcilePersistedSession(from: old.persistedSessionWatch, in: &state))
    }
  }

  private func applySessionVoiceWatches(
    from old: SessionWatchedValues,
    into state: inout State,
    effects: inout [Effect<Action>]
  ) {
    // Each admission and answer of a voice prompt re-reads the pinned
    // session and retunes the watchdog, as a typed send and its reply do.
    let admittedPromptIDs = state.voice?.admittedPromptIDs ?? []
    if old.voiceAdmittedPromptIDs != admittedPromptIDs,
       let session = state.session,
       state.voice?.target.sessionID == session.id {
      effects.append(.merge(.send(.refreshRequested(.runState)), watchdog(&state)))
    }

    // The call mirrors whether the family is blocked on a native approval
    // the call cannot settle.
    let targetPendingRequests = SessionWatchedValues.makeVoiceTargetPendingRequests(&state)
    if old.voiceTargetPendingRequests != targetPendingRequests {
      let needsInput = state.hasPendingRequests
      state.voice?.targetNeedsInput = needsInput
    }

    // A compaction in the call's session drops the delegation header from its
    // context, so the next delegation explains itself again (D4a).
    if old.voiceCompaction != state.voiceCompaction, let mark = state.voiceCompaction {
      effects.append(.send(.voice(.presented(.compactionObserved(mark)))))
    }

    // The call hears which page is open over the session. Debounced, so a
    // burst of navigation sends one update; scrolling sends none.
    let viewing = SessionWatchedValues.makeVoiceViewing(&state)
    if old.voiceViewing != viewing {
      if let voice = state.voice {
        if voice.viewing != state.browser.viewing {
          let page = state.browser.viewing
          let clock = clock
          effects.append(
            .run { send in
              try await clock.sleep(for: .milliseconds(600))
              await send(.voice(.presented(.viewingChanged(page))))
            }
            .cancellable(id: CancelID.voiceViewing, cancelInFlight: true)
          )
        }
      } else {
        effects.append(.cancel(id: CancelID.voiceViewing))
      }
    }

    // A call on a draft creates its session with the draft's model; on a
    // session, its next delegation applies a pick still waiting.
    if old.sendModel != state.sendModel {
      state.syncVoiceModel()
      let model = state.pendingModel
      state.sessionSheet?.pendingModel = model
    }

    // When the attached session gets a generated or edited title, tell the voice model.
    if let voice = state.voice,
       let sessionID = voice.target.sessionID,
       old.voiceSessionName.sessionID == sessionID,
       old.voiceSessionName.title != voice.sessionTitle {
      effects.append(.send(.voice(.presented(.sessionRenamed(voice.sessionTitle)))))
    }
  }

  /// One function per run of cases, tried in this order: a single closure of
  /// every case took the type checker about a minute. A helper that doesn't
  /// take the action sets `passes`, and the next runs after it returns. Had
  /// each helper's `default` call the next, an action late in the chain held
  /// all their unoptimized frames at once and overflowed a phone's 1 MB main
  /// thread in Debug (`SessionFeatureStackBudgetTests`).
  static let coreSteps: [(SessionFeature) -> (inout State, Action, inout Bool) -> Effect<Action>] = [
    reduceCallAndBindings, reduceStream, reducePendingInputs, reduceSending, reduceDictation,
    reduceRunLifecycle, reduceModelsAndFamily, reduceBrowserAndBackgroundWork, reduceAttachments,
    reduceRequests, reduceSessionMedia, reduceHistory,
  ]

  func reduceCore(_ state: inout State, _ action: Action) -> Effect<Action> {
    for step in Self.coreSteps {
      var passes = false
      let effect = step(self)(&state, action, &passes)
      if !passes { return effect }
    }
    return .none
  }

  private var streamChain: Reduce<State, Action> {
    Reduce { state, action in
      let old = Self.makeStreamWatches(&state)
      let effect = reduceCore(&state, action)
      return .merge(effect, applyStreamWatches(from: old, into: &state))
    }
  }

  @inline(never)
  private static func makeStreamWatches(_ state: inout State) -> ReducerWatchBox<StreamWatchedValues> {
    ReducerWatchBox(StreamWatchedValues(&state))
  }

  @inline(never)
  private func applyStreamWatches(from oldBox: ReducerWatchBox<StreamWatchedValues>, into state: inout State) -> Effect<Action> {
    let old = oldBox.value
    var effects: [Effect<Action>] = []

    // One place cancels superseded run-state work: Stop's retries and reads,
    // the read after a run's end, and Send Now's wake.
    if old.runWorkGeneration != state.runWorkGeneration {
      let gen = old.runWorkGeneration
      effects.append(.merge(
        .cancel(id: CancelID.interrupt(gen)), .cancel(id: CancelID.interruptSettle(gen)),
        .cancel(id: CancelID.runEndCheck(gen)), .cancel(id: CancelID.strandedSteer(gen))
      ))
    }

    // In the action that starts or ends a run, so the transcript's first
    // frame after it already has Starting Up or the finale.
    let newSignal = state.workingRunSignal
    if old.workingRunSignal != newSignal {
      let finale = state.workingRun.finale
      state.updateWorkingRun(from: old.workingRunSignal)
      let next: WorkingRun.Finale? = state.workingRun.finale
      var event: String?
      if newSignal.isRunning != old.workingRunSignal.isRunning {
        if newSignal.isRunning {
          event = "start"
        } else if let next, next != finale {
          event = next.kind == .pending ? "pending" : "finale"
        } else {
          event = "end"
        }
      } else if let next, next != finale, finale?.kind == .pending {
        event = "finale"
      }
      if let event { LabMarks.mark("working_run:" + event, sessionID: newSignal.sessionID) }
    }

    // A queued send's message started with its pick still waiting.
    if old.queuedPickDue != state.queuedPickDue {
      effects.append(applyDueModelPick(&state))
    }
    if old.queuedAgentPickDue != state.queuedAgentPickDue {
      effects.append(applyDueAgentPick(&state))
    }

    // A run starting or settling, a request or a queued message, the
    // stream's health: running timers move to the cadence that now fits.
    let newCadence = state.timedReadCadence
    if old.timedReadCadence != newCadence {
      effects.append(.merge(
        old.timedReadCadence.pendingWork != newCadence.pendingWork ? retunePendingWork(&state) : .none,
        old.timedReadCadence.watchdog != newCadence.watchdog && state.watchdogSchedule != nil ? watchdog(&state) : .none
      ))
    }

    return effects.isEmpty ? .none : .merge(effects)
  }

  private func coreChain(stream: Reduce<State, Action>) -> some Reducer<State, Action> {
    let shellOutput = ShellOutputFeature()
    let sessionSheet = SessionSheetFeature()
    let folderBrowser = FolderBrowserFeature()
    let sessionMedia = SessionMediaFeature()
    let voice = VoiceFeature()
    return stream
    .ifLet(\.$shellOutput, action: \.shellOutput) {
      shellOutput.boxed()
    }
    .boxed()
    // Plain optional `.ifLet` (not `\.$sessionSheet`): `sessionSheet` runs
    // header `…` menu actions and confirmations while the sheet is closed and
    // keeps in-flight fork/export work alive across sheet dismissal.
    .ifLet(\.sessionSheet, action: \.sessionSheet) {
      sessionSheet.boxed()
    }
    .boxed()
    .ifLet(\.$folderBrowser, action: \.folderBrowser) {
      folderBrowser.boxed()
    }
    .boxed()
    .ifLet(\.$sessionMedia, action: \.sessionMedia) {
      sessionMedia.boxed()
    }
    .boxed()
    .ifLet(\.$voice, action: \.voice) {
      voice.boxed()
    }
    .boxed()
  }
}

extension SessionFeature.State {
  /// What the composer's chrome needs from the draft (`draftShape`): it
  /// changes as the first character comes or the last one goes, not on
  /// every keystroke.
  nonisolated struct DraftShape: Equatable, Sendable {
    var isEmpty = true
    /// Something besides whitespace: there's text to send.
    var hasText = false

    init() {}

    init(_ draft: String) {
      isEmpty = draft.isEmpty
      hasText = draft.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }
  }
}
