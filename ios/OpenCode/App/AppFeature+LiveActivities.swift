import ComposableArchitecture
import Foundation

extension AppFeature {
  private struct LiveActivityWatchedValues {
    var hadVoiceCallActivity: Bool
    var hadDictationActivity: Bool
    var sessionActivityHomeID: String?
    var callLogID: UUID?

    init(_ state: inout State) {
      hadVoiceCallActivity = state.home?.voiceCallActivity != nil
      hadDictationActivity = state.home?.dictationActivity != nil
      sessionActivityHomeID = state.home?.sessionActivity == nil ? nil : state.home?.id
      callLogID = state.home?.sessionDetail?.voice?.callLogID
    }
  }

  /// Home's Live Activities and call log that can't outlive it: leaving Home (or another
  /// server's replacing it) ends them here, since Home never sees itself go.
  func endingLiveActivitiesWithHome<Base: Reducer<State, Action>>(_ base: Base) -> some Reducer<State, Action> {
    Reduce { state, action in
      let old = Self.makeLiveActivityWatches(&state)
      let effect = base._reduce(into: &state, action: action)
      return .merge(effect, applyLiveActivityWatches(from: old, into: &state))
    }
  }

  @inline(never)
  private static func makeLiveActivityWatches(_ state: inout State) -> ReducerWatchBox<LiveActivityWatchedValues> {
    ReducerWatchBox(LiveActivityWatchedValues(&state))
  }

  @inline(never)
  private func applyLiveActivityWatches(
    from oldBox: ReducerWatchBox<LiveActivityWatchedValues>,
    into state: inout State
  ) -> Effect<Action> {
    let old = oldBox.value
    var effects: [Effect<Action>] = []
    // Leaving Home cancels a call without Home seeing it end.
    let hasVoiceCallActivity = state.home?.voiceCallActivity != nil
    if old.hadVoiceCallActivity != hasVoiceCallActivity, old.hadVoiceCallActivity, state.home == nil {
      let voiceLiveActivity = voiceLiveActivity
      effects.append(.run { _ in await voiceLiveActivity.update(nil, nil) })
    }
    // So does a recording's.
    let hasDictationActivity = state.home?.dictationActivity != nil
    if old.hadDictationActivity != hasDictationActivity, old.hadDictationActivity, state.home == nil {
      let dictationLiveActivity = dictationLiveActivity
      effects.append(.run { _ in await dictationLiveActivity.update(nil, nil) })
    }
    // And a followed run's, which can't update once its Home is gone.
    let currentSessionActivityHomeID = state.home?.sessionActivity == nil ? nil : state.home?.id
    if old.sessionActivityHomeID != currentSessionActivityHomeID,
       let oldHomeID = old.sessionActivityHomeID,
       state.home?.id != oldHomeID {
      let sessionLiveActivity = sessionLiveActivity
      effects.append(.run { _ in await sessionLiveActivity.update(nil, nil) })
    }
    // A call that goes with its Home never reaches a terminal phase, so
    // its log is saved here (saving one already saved does nothing).
    let currentCallLogID = state.home?.sessionDetail?.voice?.callLogID
    if old.callLogID != currentCallLogID, let oldCallLogID = old.callLogID {
      let voiceCallLog = voiceCallLog
      effects.append(.run { _ in voiceCallLog.finish(oldCallLogID) })
    }
    return effects.isEmpty ? .none : .merge(effects)
  }

  private struct AppHomeWatchedValues {
    var keepsScreenAwake: Bool
    var callIsOutOfSight: Bool
    var whatsNewBefore: WhatsNewFeature.State?

    init(_ state: inout State) {
      keepsScreenAwake = state.keepsScreenAwake
      callIsOutOfSight = state.callIsOutOfSight
      whatsNewBefore = state.home?.whatsNew
    }
  }

  func watchingHomePresentation<Base: Reducer<State, Action>>(_ base: Base) -> some Reducer<State, Action> {
    Reduce { state, action in
      let old = Self.makeAppHomeWatches(&state)
      let effect = base._reduce(into: &state, action: action)
      return .merge(effect, applyAppHomeWatches(from: old, into: &state, action: action))
    }
  }

  @inline(never)
  private static func makeAppHomeWatches(_ state: inout State) -> ReducerWatchBox<AppHomeWatchedValues> {
    ReducerWatchBox(AppHomeWatchedValues(&state))
  }

  @inline(never)
  private func applyAppHomeWatches(
    from oldBox: ReducerWatchBox<AppHomeWatchedValues>,
    into state: inout State,
    action: Action
  ) -> Effect<Action> {
    let old = oldBox.value
    var effect: Effect<Action> = .none
    // Watched from here, not Home, so leaving Home mid-call lets the screen
    // sleep again too.
    if old.keepsScreenAwake != state.keepsScreenAwake {
      // Set at once rather than from an effect, so a quick on-then-off (a
      // call that fails as it starts) can't land out of order.
      screenAwake.set(state.keepsScreenAwake)
    }
    // The call's delegator hears whether the user can see the app: only on
    // a change, and for a call started in the background too.
    if old.callIsOutOfSight != state.callIsOutOfSight, state.home?.sessionDetail?.voice != nil {
      effect = .send(.home(.sessionDetail(.presented(.voice(.presented(.appVisibilityChanged(state.isInForeground)))))))
    }
    WhatsNewAcrossHomes.reconcile(
      before: old.whatsNewBefore,
      into: &state,
      action: action
    )
    return effect
  }
}
