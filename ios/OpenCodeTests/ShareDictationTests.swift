import AVFAudio
import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

@MainActor
private final class MockShareDictationHarness {
  private var continuations: [Int: AsyncThrowingStream<ShareDictationEvent, Error>.Continuation] = [:]
  private var stopWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
  private(set) var startedIDs: [Int] = []
  private(set) var stoppedIDs: [Int] = []
  private(set) var cancelledIDs: [Int] = []
  var onStop: ((Int, AsyncThrowingStream<ShareDictationEvent, Error>.Continuation) -> Void)?

  var client: ShareDictationClient {
    ShareDictationClient(
      start: { [weak self] id, _ in
        AsyncThrowingStream { continuation in
          guard let self else {
            continuation.finish()
            return
          }
          self.startedIDs.append(id)
          self.continuations[id] = continuation
        }
      },
      stop: { [weak self] id in
        guard let self else { return }
        self.stoppedIDs.append(id)
        if let continuation = self.continuations[id], let onStop = self.onStop {
          onStop(id, continuation)
        } else {
          await withCheckedContinuation { waiter in
            self.stopWaiters[id] = waiter
          }
        }
      },
      cancel: { [weak self] id in
        guard let self else { return }
        self.cancelledIDs.append(id)
        self.continuations.removeValue(forKey: id)?.finish()
        self.stopWaiters.removeValue(forKey: id)?.resume()
      }
    )
  }

  func yield(_ event: ShareDictationEvent, for id: Int = 1) {
    continuations[id]?.yield(event)
  }

  func finish(id: Int = 1) {
    continuations.removeValue(forKey: id)?.finish()
    stopWaiters.removeValue(forKey: id)?.resume()
  }

  func fail(_ error: Error, id: Int = 1) {
    continuations.removeValue(forKey: id)?.finish(throwing: error)
    stopWaiters.removeValue(forKey: id)?.resume()
  }
}

/// The share model's draft and Send, as the controller sees them.
@MainActor
private final class DraftBox {
  var text: String
  private(set) var writes = 0
  private(set) var sentPayloads: [String] = []
  var sends: Int { sentPayloads.count }

  init(_ text: String) { self.text = text }

  func controller(isEnabled: Bool = true, harness: MockShareDictationHarness) -> ShareDictationController {
    ShareDictationController(
      isEnabled: isEnabled,
      client: harness.client,
      readDraft: { [unowned self] in text },
      writeDraft: { [unowned self] in
        writes += 1
        text = $0
      },
      onSendReady: { [unowned self] in sentPayloads.append(text) }
    )
  }
}

@MainActor
struct ShareDictationTests {
  private let server = OpenCodeServer(url: "https://example.test", username: "", password: "")

  private func drain() async {
    for _ in 0..<8 {
      await Task.yield()
    }
  }

  // MARK: - Experimental Gate & App Group Sync

  @Test func disabledExperimentKeepsDictationInert() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Existing note")
    let controller = draft.controller(isEnabled: false, harness: harness)

    #expect(!controller.isEnabled)
    controller.pressBegan()
    await drain()

    #expect(controller.phase == .idle)
    #expect(controller.hold == nil)
    #expect(harness.startedIDs.isEmpty)
    #expect(draft.text == "Existing note")
    #expect(draft.sends == 0)
  }

  @Test func appGroupSwitchDefaultsOffAndSyncsCleanly() {
    let suite = "share-dictation-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    #expect(ShareDictationSettings.isEnabled(in: defaults) == false)
    ShareDictationSettings.sync(true, to: defaults)
#if APP_STORE
    #expect(ShareDictationSettings.isEnabled(in: defaults) == false)
    #expect(defaults.object(forKey: ShareDictationSettings.key) == nil)
#else
    #expect(ShareDictationSettings.isEnabled(in: defaults) == true)
    ShareDictationSettings.sync(false, to: defaults)
    #expect(ShareDictationSettings.isEnabled(in: defaults) == false)
#endif
  }

#if !APP_STORE
  @Test func togglingExperimentOrAllExperimentsSyncsToAppGroup() async {
    let suite = "share-dictation-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let synced = LockIsolated<[Bool]>([])
    await withDependencies {
      $0.defaultAppStorage = defaults
    } operation: {
      let store = TestStore(
        initialState: HomeSettingsFeature.State(server: server, isSidebarShown: Shared(value: false))
      ) {
        HomeSettingsFeature()
      } withDependencies: {
        $0.shareInbox.syncDictation = { enabled in
          synced.withValue { $0.append(enabled) }
        }
        $0.soundEffects = .testValue
      }
      store.exhaustivity = .off(showSkippedAssertions: false)

      await store.send(.experimentalFeatureChanged(.shareSheetDictation, true))
      await store.send(.experimentalFeatureChanged(.shareSheetDictation, false))
      await store.send(.allExperimentsChanged(true))
      await store.finish()
      await store.skipReceivedActions(strict: false)
      await store.send(.allExperimentsChanged(false))
      await store.finish()
      await store.skipReceivedActions(strict: false)
    }

    #expect(synced.value == [true, false, true, false])
  }

  @Test func launchMigrationSyncsShareSheetDictationAfterAdoptingAllExperiments() async {
    let suite = "share-dictation-launch-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set(true, forKey: "experimental-all")
    let synced = LockIsolated<[Bool]>([])

    await withDependencies {
      $0.defaultAppStorage = defaults
      $0.experimentalFeatures = .liveValue
      $0.shareInbox.syncDictation = { enabled in
        synced.withValue { $0.append(enabled) }
      }
      $0.keychainStorage = .inMemory()
    } operation: {
      let feature = AppFeature()
      feature.migrateSettingsIfNeeded(savedServers: [server])
    }

    #expect(synced.value == [true])
  }
#endif

  @Test func shareExtensionCarriesMicrophoneUsageDescription() throws {
    let appDescription = try #require(
      Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String
    )
    let appexURL = try #require(Bundle.main.builtInPlugInsURL?.appending(component: "OpenCodeShare.appex"))
    let shareDescription = try #require(
      Bundle(url: appexURL)?.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String
    )
    #expect(shareDescription == appDescription)
    #expect(Bundle(url: appexURL)?.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") == nil)
  }

  // MARK: - The Draft Is Never Touched While Recording

  @Test func liveWordsStayOutOfTheDraftUntilStopLandsThem() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    #expect(controller.phase == .starting)
    #expect(controller.hold == ShareDictationController.Hold())
    controller.pressLocked()
    await drain()

    harness.yield(.ready)
    harness.yield(.level(0.62))
    harness.yield(.transcript("Fix"))
    await drain()
    #expect(controller.phase == .recording)
    #expect(controller.levels.level > 0.6)
    harness.yield(.transcript("Fix the Share Sheet margin"))
    await drain()
    // Volatile results never reach the composer.
    #expect(draft.text == "")
    #expect(draft.writes == 0)

    controller.stop()
    #expect(controller.phase == .finishing(send: false))
    await drain()
    #expect(harness.stoppedIDs == [1])
    harness.yield(.transcript("Fix the Share Sheet margin."))
    await drain()
    // Still finalizing: still nothing in the draft.
    #expect(draft.writes == 0)
    harness.finish(id: 1)
    await drain()

    #expect(controller.phase == .idle)
    #expect(controller.hold == nil)
    #expect(controller.levels.level == 0)
    #expect(draft.text == "Fix the Share Sheet margin.")
    #expect(draft.writes == 1)
    #expect(draft.sends == 0)
  }

  @Test(arguments: [
    ("Context:", "reproduces on Safari", "Context: reproduces on Safari"),
    ("Trailing space ", "kept once", "Trailing space kept once"),
    ("Done", ", thanks", "Done, thanks"),
    ("你好", "世界", "你好世界"),
    ("Line one\n", "line two", "Line one\nline two"),
  ])
  func stopAppendsAfterTypedTextWithSmartJoins(_ typed: String, _ spoken: String, _ expected: String) async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox(typed)
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript(spoken))
    await drain()
    #expect(draft.text == typed)

    controller.stop()
    await drain()
    harness.finish()
    await drain()
    #expect(draft.text == expected)
  }

  @Test func stoppingWithNoSpeechLeavesTypedDraftAlone() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Already typed")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.ready)
    harness.yield(.transcript("   "))
    await drain()

    controller.stop()
    await drain()
    harness.finish()
    await drain()
    #expect(draft.text == "Already typed")
    #expect(draft.writes == 0)
    #expect(controller.phase == .idle)
  }

  // MARK: - Cancel

  @Test func cancelDiscardsTheWordsAndNeverWritesTheDraft() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Keep only this")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("discarded words"))
    await drain()

    // Even while Send waits for the last words, Cancel ends it at once.
    controller.send()
    #expect(controller.isFinishingToSend)
    await drain()

    controller.cancel()
    #expect(controller.phase == .idle)
    #expect(controller.hold == nil)
    #expect(controller.feedback.kind == .cancel)
    #expect(harness.cancelledIDs == [1])
    await drain()
    #expect(draft.text == "Keep only this")
    #expect(draft.writes == 0)
    #expect(draft.sends == 0)
  }

  // MARK: - Send

  @Test func sendFinalizesTheWordsIntoTheDraftAndSendsOnce() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Check:")
    let controller = draft.controller(harness: harness)
    harness.onStop = { _, continuation in
      continuation.yield(.transcript("why is line 42 slow?"))
      continuation.finish()
    }

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("why is line"))
    await drain()
    #expect(draft.text == "Check:")

    controller.send()
    #expect(controller.isFinishingToSend)
    await drain()

    #expect(controller.phase == .idle)
    #expect(draft.text == "Check: why is line 42 slow?")
    #expect(draft.sentPayloads == ["Check: why is line 42 slow?"])
  }

  @Test func tappingSendWhileStopIsFinalizingUpgradesToSendOnce() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("Ship it"))
    await drain()

    controller.stop()
    #expect(controller.phase == .finishing(send: false))
    controller.send()
    #expect(controller.isFinishingToSend)

    harness.finish()
    await drain()
    #expect(controller.phase == .idle)
    #expect(draft.text == "Ship it")
    #expect(draft.sends == 1)
  }

  // MARK: - The Held Mic (as `SessionFeature+Dictation`)

  @Test func releasingAHoldWithNothingArmedFinalizesAndSends() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)
    harness.onStop = { _, continuation in continuation.finish() }

    controller.pressBegan()
    #expect(controller.feedback.kind == .tap)
    await drain()
    harness.yield(.ready)
    harness.yield(.transcript("Summarize this page"))
    await drain()
    #expect(draft.text == "")

    controller.pressReleased()
    #expect(controller.isFinishingToSend)
    #expect(controller.hold?.isLocked == false)
    await drain()
    #expect(draft.text == "Summarize this page")
    #expect(draft.sends == 1)
    #expect(controller.hold == nil)
  }

  @Test func releasingWhileStillPreparingLocksHandsFreeInsteadOfSending() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    #expect(controller.phase == .starting)
    controller.pressReleased()
    #expect(controller.phase == .starting)
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true))
    await drain()
    #expect(harness.stoppedIDs.isEmpty)
    #expect(draft.sends == 0)

    harness.yield(.ready)
    harness.yield(.transcript("still listening"))
    await drain()
    #expect(controller.phase == .recording)
    #expect(draft.text == "")
  }

  @Test func aQuickTapLocksHandsFree() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true))
    #expect(controller.feedback.kind == .selection)
    // A later lift (or a second lock) changes nothing.
    controller.pressReleased()
    controller.pressLocked()
    #expect(controller.phase == .starting)
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true))
  }

  @Test func slidingUpArmsLockAndLettingGoLocksBySliding() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    await drain()
    harness.yield(.ready)
    await drain()
    var tracker = DictationHoldTracker()
    tracker.update(CGSize(width: 0, height: -60))
    controller.pressArmed(tracker.armed)
    #expect(controller.hold?.armed == .lock)
    #expect(controller.feedback.kind == .threshold)

    controller.pressReleased()
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true, armed: .lock))
    #expect(controller.phase == .recording)
    #expect(controller.feedback.kind == .selection)
    #expect(draft.sends == 0)
  }

  @Test func slidingLeftArmsCancelAndLettingGoCancels() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Typed before")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    await drain()
    harness.yield(.transcript("never kept"))
    await drain()
    var tracker = DictationHoldTracker()
    tracker.update(CGSize(width: -100, height: 0))
    controller.pressArmed(tracker.armed)
    #expect(controller.hold?.armed == .cancel)
    // Sliding back disarms with a tick.
    controller.pressArmed(nil)
    #expect(controller.hold?.armed == nil)
    #expect(controller.feedback.kind == .selection)
    controller.pressArmed(.cancel)

    controller.pressReleased()
    #expect(controller.phase == .idle)
    #expect(harness.cancelledIDs == [1])
    await drain()
    #expect(draft.text == "Typed before")
    #expect(draft.writes == 0)
    #expect(draft.sends == 0)
  }

  @Test func theSystemTakingTheTouchLocksAndNeverSends() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    await drain()
    harness.yield(.ready)
    harness.yield(.transcript("half a thought"))
    await drain()
    let before = controller.feedback
    controller.pressLocked(isTapped: false)
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true))
    #expect(controller.feedback == before)
    await drain()
    #expect(harness.stoppedIDs.isEmpty)
    #expect(draft.sends == 0)
    #expect(draft.text == "")
  }

  @Test func aPressWhileARecordingFinishesStartsNothing() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    controller.stop()
    controller.pressBegan()
    #expect(controller.phase == .finishing(send: false))
    #expect(harness.startedIDs == [1])
  }

  // MARK: - Away From the Host App

  @Test func lettingGoWhileTheHostIsInactiveLocksInsteadOfSending() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    await drain()
    harness.yield(.ready)
    harness.yield(.transcript("Control Center came down"))
    await drain()
    controller.isHostActive = false
    controller.pressReleased()
    #expect(controller.hold == ShareDictationController.Hold(isLocked: true))
    #expect(controller.phase == .recording)
    await drain()
    #expect(harness.stoppedIDs.isEmpty)
    #expect(draft.sends == 0)
  }

  @Test func aSendFinishingBehindTheHostLeavesTheWordsInTheDraft() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("Waits for me"))
    await drain()
    controller.send()
    controller.isHostActive = false
    #expect(controller.phase == .finishing(send: false))
    // Back before the last words land: still a draft, as the composer does.
    controller.isHostActive = true
    harness.finish()
    await drain()
    #expect(controller.phase == .idle)
    #expect(draft.text == "Waits for me")
    #expect(draft.sends == 0)
  }

  @Test func sendTappedBehindTheHostFinishesIntoTheDraft() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("From Split View"))
    await drain()
    controller.isHostActive = false
    controller.send()
    #expect(controller.phase == .finishing(send: false))
    controller.isHostActive = true
    harness.finish()
    await drain()
    #expect(draft.text == "From Split View")
    #expect(draft.sends == 0)
  }

  // MARK: - Levels

  @Test func levelsFeedTheScopeBoundedAndResetWhenTheRecordingEnds() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.level(1.7))
    await drain()
    #expect(controller.levels.level == 1)
    harness.yield(.level(-0.3))
    await drain()
    #expect(controller.levels.level == 0)
    harness.yield(.level(0.4))
    await drain()
    #expect(abs(controller.levels.level - 0.4) < 0.0001)
    // The hold circle's follower eases toward the level and decays in silence.
    let follower = DictationLevelFollower()
    let start = Date()
    _ = follower.step(to: 0, at: start)
    let risen = follower.step(to: controller.levels.level, at: start.addingTimeInterval(0.05))
    #expect(risen > 0 && risen < 0.4)
    let fallen = follower.step(to: 0, at: start.addingTimeInterval(0.1))
    #expect(fallen < risen)

    controller.cancel()
    #expect(controller.levels.level == 0)
  }

  // MARK: - Error Handling & Dismiss Teardown

  @Test(arguments: [
    ShareDictationError.microphoneDenied,
    .lowMemory,
    .localeUnsupported,
    .audioUnavailable,
  ])
  func errorsSurfaceCleanCopyKeepHeardWordsAndNeverSend(_ failure: ShareDictationError) async throws {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Draft")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.level(0.8))
    harness.yield(.transcript("heard so far"))
    controller.send()
    await drain()
    harness.fail(failure)
    await drain()

    #expect(controller.phase == .idle)
    #expect(controller.hold == nil)
    #expect(controller.levels.level == 0)
    #expect(controller.feedback.kind == .error)
    #expect(draft.sends == 0)
    // What was heard waits in the draft, for editing.
    #expect(draft.text == "Draft heard so far")
    let message = try #require(controller.errorMessage)
    #expect(message.hasPrefix("Couldn’t "))
    #expect(!message.hasSuffix("."))

    controller.clearError()
    #expect(controller.errorMessage == nil)

    let helperError = NSError(
      domain: NSCocoaErrorDomain,
      code: NSXPCConnectionInterrupted,
      userInfo: [NSLocalizedDescriptionKey: "Couldn’t communicate with a helper application."]
    )
    #expect(ShareDictationController.userMessage(for: helperError) == ShareDictationError.audioUnavailable.errorDescription)
  }

  @Test func teardownCancelsSynchronouslyKeepsNothingAndNeverSends() async {
    let harness = MockShareDictationHarness()
    let draft = DraftBox("Initial")
    let controller = draft.controller(harness: harness)

    controller.pressBegan()
    controller.pressLocked()
    await drain()
    harness.yield(.transcript("spoken words"))
    await drain()

    controller.send()
    let before = controller.feedback
    controller.teardown()
    // `teardown()` invokes `client.cancel` synchronously on `@MainActor` before sheet deinit.
    #expect(harness.cancelledIDs == [1])
    #expect(controller.phase == .idle)
    #expect(controller.hold == nil)
    #expect(controller.feedback == before)
    await drain()
    #expect(draft.text == "Initial")
    #expect(draft.writes == 0)
    #expect(draft.sends == 0)
  }

  // MARK: - Pre-Model Audio

  @Test func pendingAudioKeepsEarlySpeechInOrderWithinItsByteCap() throws {
    let format = try #require(
      AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
    )
    func buffer(_ marker: Float, frames: AVAudioFrameCount = 1_024) throws -> AVAudioPCMBuffer {
      let made = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 16)))
      made.frameLength = frames
      if frames > 0 { made.floatChannelData?[0][0] = marker }
      return made
    }
    #expect(SharePendingAudio.byteCount(of: try buffer(0)) == 4_096)

    var pending = SharePendingAudio(capacity: 10_000)
    #expect(pending.append(try buffer(1)))
    #expect(pending.append(try buffer(2)))
    // A third 4 KB buffer would pass the cap: the start of the speech is kept.
    #expect(!pending.append(try buffer(3)))
    #expect(pending.bytes == 8_192)
    #expect(!pending.append(try buffer(4, frames: 0)))

    let drained = pending.drain()
    #expect(drained.map { $0.floatChannelData?[0][0] } == [1, 2])
    #expect(pending.bytes == 0)
    #expect(pending.buffers.isEmpty)
    #expect(SharePendingAudio.defaultCapacity == 6 * 1_048_576)
  }

  // MARK: - The Bar's Geometry

  @Test func theHeldMicsGeometryMatchesTheComposers() {
    let mic = CGPoint(x: 300, y: 374)
    #expect(DictationHoldGeometry.lockCenter(aboveMic: mic) == CGPoint(x: 300, y: 374 - 34 - 30 - 19))
    #expect(DictationHoldGeometry.scopeLeadingInset(holding: true) == 84)
    #expect(DictationHoldGeometry.scopeLeadingInset(holding: false) == 52)
    // Locked: the scope ends before Stop and Send.
    #expect(DictationHoldGeometry.scopeTrailingInset(holding: false, micCenterX: 300, barWidth: 360, follow: .zero, spacing: 2) == 98)
    // Held: it runs up to the circle and follows it left.
    #expect(DictationHoldGeometry.scopeTrailingInset(holding: true, micCenterX: 300, barWidth: 360, follow: .zero, spacing: 2) == 108)
    #expect(DictationHoldGeometry.scopeTrailingInset(holding: true, micCenterX: 300, barWidth: 360, follow: CGSize(width: -20, height: 0), spacing: 2) == 128)
    // Feedback stays within 0...1 however far the finger goes.
    #expect(DictationHoldGeometry.lockProgress(CGSize(width: 0, height: -400)) == 1)
    #expect(DictationHoldGeometry.cancelProgress(CGSize(width: -400, height: 0)) == 1)
    #expect(DictationHoldGeometry.cancelProgress(CGSize(width: 0, height: -400)) == 0)
    let follow = DictationHoldGeometry.follow(CGSize(width: 0, height: -400))
    #expect(follow.height == -(DictationHoldTracker.lockDistance * 0.3 + 4))
  }

  // MARK: - PCM Conversion, Resampling & Speech Metering

  @Test func pcmBufferConversionAndRMSMeteringHandleSilenceUnalignedSlicesAndSpeech() throws {
    #expect(ShareDictationPCM.makeInt16Buffer(from: Data(), sampleRate: 16_000) == nil)
    #expect(ShareDictationPCM.makeInt16Buffer(from: Data([0x01]), sampleRate: 16_000) == nil)
    #expect(ShareDictationPCM.makeInt16Buffer(from: Data([0, 0]), sampleRate: 0) == nil)

    let silentSamples = [Int16](repeating: 0, count: 512)
    let silentData = silentSamples.withUnsafeBufferPointer { Data(buffer: $0) }
    let silentBuffer = try #require(ShareDictationPCM.makeInt16Buffer(from: silentData, sampleRate: 16_000))
    #expect(silentBuffer.frameLength == 512)
    #expect(silentBuffer.format.commonFormat == .pcmFormatInt16)
    #expect(silentBuffer.format.channelCount == 1)
    #expect(DictationLevels.level(of: silentBuffer) == 0)

    let quietSamples = (0..<512).map { index in
      Int16(sin(Double(index) * 0.2) * 800)
    }
    let loudSamples = (0..<512).map { index in
      Int16(sin(Double(index) * 0.2) * 14_000)
    }
    let quietData = quietSamples.withUnsafeBufferPointer { Data(buffer: $0) }
    let loudData = loudSamples.withUnsafeBufferPointer { Data(buffer: $0) }
    // Odd-byte prefix creates an unaligned `Data` slice (`memcpy` into aligned `AVAudioPCMBuffer`).
    var unalignedContainer = Data([0x7F])
    unalignedContainer.append(loudData)
    let unalignedLoudSlice = unalignedContainer.dropFirst()

    let quietBuffer = try #require(ShareDictationPCM.makeInt16Buffer(from: quietData, sampleRate: 16_000))
    let loudBuffer = try #require(ShareDictationPCM.makeInt16Buffer(from: unalignedLoudSlice, sampleRate: 16_000))
    let quietLevel = DictationLevels.level(of: quietBuffer)
    let loudLevel = DictationLevels.level(of: loudBuffer)
    #expect(quietLevel > 0)
    #expect(loudLevel > quietLevel)
    #expect(loudLevel <= 1)

    // Resampling 48 kHz Float32 hardware tap buffers down to 16 kHz mono Int16.
    let target = try #require(
      AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
    )
    let converter = try #require(ShareAudioBufferConverter(targetFormat: target))
    let sourceFormat = try #require(
      AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)
    )
    let sourceBuffer = try #require(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: 960))
    sourceBuffer.frameLength = 960
    let channel = try #require(sourceBuffer.floatChannelData?[0])
    for index in 0..<960 {
      channel[index] = Float(sin(Double(index) * 0.1) * 0.35)
    }
    #expect(DictationLevels.level(of: sourceBuffer) > 0.5)

    let converted = try #require(converter.convert(sourceBuffer))
    #expect(converted.format.commonFormat == .pcmFormatInt16)
    #expect(converted.format.channelCount == 1)
    #expect(converted.format.sampleRate == 16_000)
    #expect(converted.frameLength == 320)

    // Matching-format render-tap buffers copy by default so reusable tap memory cannot alias.
    let tapBuffer = try #require(AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4))
    tapBuffer.frameLength = 4
    let tapSamples = try #require(tapBuffer.int16ChannelData?[0])
    for index in 0..<4 { tapSamples[index] = Int16(100 + index) }

    let unownedCopy = try #require(converter.convert(tapBuffer, ownsMemory: false))
    let ownedPassThrough = try #require(converter.convert(tapBuffer, ownsMemory: true))
    tapSamples[0] = -999
    #expect(unownedCopy.int16ChannelData?[0][0] == 100)
    #expect(ownedPassThrough.int16ChannelData?[0][0] == -999)
  }

  @Test func transcriptAccumulatorReplacesVolatilesAndJoinsCleanly() {
    var accumulator = ShareTranscriptAccumulator()
    #expect(accumulator.apply("Hello", isFinal: false) == "Hello")
    #expect(accumulator.apply("Hello world", isFinal: false) == "Hello world")
    #expect(accumulator.apply("Hello world.", isFinal: true) == "Hello world.")
    #expect(accumulator.apply("Next", isFinal: false) == "Hello world. Next")
    #expect(accumulator.apply("Next sentence", isFinal: true) == "Hello world. Next sentence")
    #expect(accumulator.apply("!", isFinal: true) == "Hello world. Next sentence!")

    var symbols = ShareTranscriptAccumulator()
    #expect(symbols.apply("Check", isFinal: true) == "Check")
    #expect(symbols.apply("(see screenshot)", isFinal: true) == "Check (see screenshot)")
    #expect(symbols.apply("/api/info", isFinal: true) == "Check (see screenshot) /api/info")
    #expect(symbols.apply("@kit", isFinal: true) == "Check (see screenshot) /api/info @kit")
    #expect(symbols.apply("#42", isFinal: true) == "Check (see screenshot) /api/info @kit #42")
    #expect(symbols.apply("“quoted”", isFinal: true) == "Check (see screenshot) /api/info @kit #42 “quoted”")
    #expect(symbols.apply("\nSecond line", isFinal: true) == "Check (see screenshot) /api/info @kit #42 “quoted”\nSecond line")

    var cjk = ShareTranscriptAccumulator()
    #expect(cjk.apply("你好", isFinal: true) == "你好")
    #expect(cjk.apply("世界", isFinal: false) == "你好世界")
  }
}