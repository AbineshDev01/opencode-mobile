import AVFoundation
import ComposableArchitecture
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

// MARK: - Formatting, sanitization & scrubber math

struct InlineAudioFormattingTests {
  @Test func formatLabelUppercasesExtensionWithFallback() {
    #expect(InlineAudioPlayerController.formatLabel(for: "voice-note.wav") == "WAV")
    #expect(InlineAudioPlayerController.formatLabel(for: "podcast/episode.M4A") == "M4A")
    #expect(InlineAudioPlayerController.formatLabel(for: "track.mp3") == "MP3")
    #expect(InlineAudioPlayerController.formatLabel(for: "untitled") == "AUDIO")
    #expect(InlineAudioPlayerController.formatLabel(for: ".hidden") == "AUDIO")
  }

  @Test func timeDisplayAtRestAndWhileLoading() {
    let unknownIdle = InlineAudioPlayerController.ClipState(phase: .idle, elapsed: 0, duration: nil)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: unknownIdle) == .resting("WAV"))

    let knownIdle = InlineAudioPlayerController.ClipState(phase: .idle, elapsed: 0, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: knownIdle) == .resting("WAV · 0:16"))

    let longIdle = InlineAudioPlayerController.ClipState(phase: .idle, elapsed: 0, duration: 3723)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "mix.mp3", state: longIdle) == .resting("MP3 · 1:02:03"))

    let loadingKnown = InlineAudioPlayerController.ClipState(phase: .loading, elapsed: 0, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: loadingKnown) == .resting("WAV · 0:16"))

    let loadingUnknown = InlineAudioPlayerController.ClipState(phase: .loading, elapsed: 0, duration: nil)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.m4a", state: loadingUnknown) == .resting("M4A"))
  }

  @Test func timeDisplayWhilePlayingPausedAndScrubbing() {
    let playing = InlineAudioPlayerController.ClipState(phase: .playing, elapsed: 5, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: playing) == .active(elapsed: "0:05", total: "0:16"))

    let paused = InlineAudioPlayerController.ClipState(phase: .paused, elapsed: 12, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: paused) == .active(elapsed: "0:12", total: "0:16"))

    // Elapsed beyond duration clamps so rounding never reads "0:20 / 0:16".
    let overshoot = InlineAudioPlayerController.ClipState(phase: .playing, elapsed: 20, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: overshoot) == .active(elapsed: "0:16", total: "0:16"))

    let noDuration = InlineAudioPlayerController.ClipState(phase: .playing, elapsed: 7, duration: nil)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: noDuration) == .active(elapsed: "0:07", total: nil))

    let nonFinite = InlineAudioPlayerController.ClipState(phase: .playing, elapsed: .nan, duration: 16)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: nonFinite) == .active(elapsed: "0:00", total: "0:16"))

    // Live scrub preview overrides active elapsed with the clamped dragged fraction.
    let scrubbed = InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: paused, scrubFraction: 0.5)
    #expect(scrubbed == .active(elapsed: "0:08", total: "0:16"))
    let scrubbedOver = InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: paused, scrubFraction: 1.5)
    #expect(scrubbedOver == .active(elapsed: "0:16", total: "0:16"))
  }

  @Test func errorMessageSanitizationNeverLeaksRawErrors() {
    let expected = "Couldn\u{2019}t play audio"
    #expect(InlineAudioPlayerController.errorMessage == expected)
    #expect(!InlineAudioPlayerController.errorMessage.contains("'"))

    let rawError = NSError(
      domain: "NSOSStatusErrorDomain",
      code: -12894,
      userInfo: [NSLocalizedDescriptionKey: "https://secret.tailnet.ts.net/token=abc failed with OSStatus -12894"]
    )
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: rawError) == expected)
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: AgentFileError.server(503)) == expected)
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: AgentFileError.notFound) == expected)
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: AgentFileError.unauthorized) == expected)
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: AgentFileError.network("raw socket detail")) == expected)
    #expect(InlineAudioPlayerController.sanitizedErrorMessage(for: nil) == expected)

    let failed = InlineAudioPlayerController.ClipState(phase: .failed, elapsed: 0, duration: 16)
    #expect(failed.errorMessage == expected)
    #expect(InlineAudioPlayerController.timeDisplay(fileName: "clip.wav", state: failed) == .failed(expected))
  }

  @Test func scrubberFractionClampingAndTargetTime() {
    #expect(InlineAudioPlayerController.clampedFraction(-0.5) == 0)
    #expect(InlineAudioPlayerController.clampedFraction(0) == 0)
    #expect(InlineAudioPlayerController.clampedFraction(0.35) == 0.35)
    #expect(InlineAudioPlayerController.clampedFraction(1) == 1)
    #expect(InlineAudioPlayerController.clampedFraction(1.8) == 1)
    #expect(InlineAudioPlayerController.clampedFraction(.nan) == 0)
    #expect(InlineAudioPlayerController.clampedFraction(.infinity) == 0)
    #expect(InlineAudioPlayerController.clampedFraction(-.infinity) == 0)

    #expect(InlineAudioPlayerController.targetTime(forFraction: 0.25, duration: 20) == 5)
    #expect(InlineAudioPlayerController.targetTime(forFraction: -2, duration: 20) == 0)
    #expect(InlineAudioPlayerController.targetTime(forFraction: 2, duration: 20) == 20)
    #expect(InlineAudioPlayerController.targetTime(forFraction: .nan, duration: 20) == 0)
    #expect(InlineAudioPlayerController.targetTime(forFraction: 0.5, duration: 0) == 0)
    #expect(InlineAudioPlayerController.targetTime(forFraction: 0.5, duration: -10) == 0)
    #expect(InlineAudioPlayerController.targetTime(forFraction: 0.5, duration: .infinity) == 0)

    #expect(InlineAudioPlayerController.accessibilityStep(for: 4) == 1)
    #expect(InlineAudioPlayerController.accessibilityStep(for: 50) == 5)
    #expect(InlineAudioPlayerController.accessibilityStep(for: 600) == 15)
    #expect(InlineAudioPlayerController.accessibilityStep(for: 0) == 5)
  }

  @Test func agentFileCardSegmentsSeparateAudioWithoutChangingVideoOrDocs() {
    let pdf = AgentFileReference(path: "spec.pdf")
    let video = AgentFileReference(path: "demo.mp4")
    let wav = AgentFileReference(path: "note.wav")
    let mp3 = AgentFileReference(path: "mix.mp3")

    // Non-audio files stay in a single horizontal strip unchanged.
    #expect(AgentFileCards.segments(for: [pdf, video], inlineAudioEnabled: true) == [.strip([pdf, video])])
    // Single audio file gets its own full-width audio segment.
    #expect(AgentFileCards.segments(for: [wav], inlineAudioEnabled: true) == [.audio(wav)])
    // Mixed list preserves exact mention order.
    #expect(
      AgentFileCards.segments(for: [pdf, wav, mp3, video], inlineAudioEnabled: true)
        == [.strip([pdf]), .audio(wav), .audio(mp3), .strip([video])]
    )
    // Without server context, falls back to the standard card strip.
    #expect(AgentFileCards.segments(for: [wav], inlineAudioEnabled: false) == [.strip([wav])])
    #expect(AgentFileCards.segments(for: [], inlineAudioEnabled: true) == [])
  }
}

// MARK: - Controller coordination, audio session ownership & state transitions

@MainActor
private final class FakeAudioHandle: InlineAudioPlayerHandle {
  let path: String
  let isStreaming: Bool
  let callbacks: InlineAudioPlayerCallbacks
  var playCount = 0
  var pauseCount = 0
  var seeks: [TimeInterval] = []
  var teardownCount = 0
  let nonisolatedTeardownCount = LockIsolated(0)

  var nonisolatedTeardown: @Sendable () -> Void {
    let counter = nonisolatedTeardownCount
    return { counter.withValue { $0 += 1 } }
  }

  init(path: String, isStreaming: Bool, callbacks: InlineAudioPlayerCallbacks) {
    self.path = path
    self.isStreaming = isStreaming
    self.callbacks = callbacks
  }

  nonisolated deinit {}

  func play() { playCount += 1 }
  func pause() { pauseCount += 1 }
  func seek(to seconds: TimeInterval) { seeks.append(seconds) }
  func teardown() { teardownCount += 1 }
}

@MainActor
private final class HandleRecorder {
  var items: [FakeAudioHandle] = []

  nonisolated deinit {}

  func record(source: InlineAudioSource, callbacks: InlineAudioPlayerCallbacks) -> FakeAudioHandle {
    let name: String
    let streaming: Bool
    switch source {
    case let .file(url):
      name = url.lastPathComponent
      streaming = false
    case let .stream(_, _, _, fileName):
      name = fileName
      streaming = true
    }
    let handle = FakeAudioHandle(path: name, isStreaming: streaming, callbacks: callbacks)
    items.append(handle)
    return handle
  }
}

@MainActor
struct InlineAudioPlayerControllerTests {
  private let server = OpenCodeServer(url: "http://127.0.0.1:9", username: "opencode", password: "pw")
  private let directory = "/Users/kit/project"
  private let clipA = AgentFileReference(path: "a.wav")
  private let clipB = AgentFileReference(path: "b.mp3")

  private func key(for file: AgentFileReference) -> InlineAudioPlayerController.Key {
    InlineAudioPlayerController.Key(file: file, server: server, directory: directory)
  }

  /// Waits a bounded number of MainActor turns until `condition` holds.
  private func settle(until condition: @MainActor () -> Bool) async {
    for _ in 0..<40 {
      if condition() { return }
      await Task.yield()
    }
  }

  private func fileBackend(_ handles: HandleRecorder) -> InlineAudioPlayerBackend {
    InlineAudioPlayerBackend(
      resolve: { file, _, _, _, _ in .file(URL(fileURLWithPath: "/tmp/\(file.name)")) },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )
  }

  @Test func playPauseResumeAndCompleteTransitionsWithAudioOwnership() async {
    let owner = AudioSessionOwner()
    let sharedFlags = LockIsolated<[Bool]>([])
    let deactivations = LockIsolated(0)
    let handles = HandleRecorder()
    let resolveCount = LockIsolated(0)

    let backend = InlineAudioPlayerBackend(
      resolve: { file, _, _, _, _ in
        resolveCount.withValue { $0 += 1 }
        return .file(URL(fileURLWithPath: "/tmp/\(file.name)"))
      },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )

    let audio = MediaPlaybackAudio(
      activate: { shared in sharedFlags.withValue { $0.append(shared) } },
      deactivate: { deactivations.withValue { $0 += 1 } },
      perform: { $0() },
      play: { _ in }
    )
    let hapticLog = LockIsolated<[String]>([])

    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: audio,
      haptics: .recording(hapticLog),
      backend: backend,
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    #expect(controller.snapshot(for: keyA).phase == .idle)

    // Idle -> Loading
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    #expect(controller.snapshot(for: keyA).phase == .loading)

    await settle { handles.items.count == 1 && handles.items[0].playCount == 1 }
    #expect(handles.items.count == 1)
    #expect(owner.activeCount == 1)
    #expect(sharedFlags.value == [false])

    // Ready -> Playing
    handles.items[0].callbacks.onReady(16)
    handles.items[0].callbacks.onTimeUpdate(5.2, 16)
    let playing = controller.snapshot(for: keyA)
    #expect(playing.phase == .playing)
    #expect(playing.duration == 16)
    #expect(playing.elapsed == 5.2)

    // Playing -> Paused (releases audio session holder)
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    #expect(controller.snapshot(for: keyA).phase == .paused)
    #expect(handles.items[0].pauseCount == 1)
    #expect(owner.activeCount == 0)
    #expect(deactivations.value == 1)

    // Paused -> Playing (resumes existing handle without re-resolving, re-activates audio)
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    #expect(controller.snapshot(for: keyA).phase == .playing)
    await settle { handles.items[0].playCount == 2 }
    #expect(resolveCount.value == 1)
    #expect(owner.activeCount == 1)

    // Ended -> Idle (keeps remembered duration, clears elapsed, releases audio session)
    handles.items[0].callbacks.onEnded()
    let afterEnd = controller.snapshot(for: keyA)
    #expect(afterEnd.phase == .idle)
    #expect(afterEnd.elapsed == 0)
    #expect(afterEnd.duration == 16)
    #expect(handles.items[0].teardownCount == 1)
    #expect(owner.activeCount == 0)
    #expect(deactivations.value == 2)
    // Play, Pause, and Resume each played one .tap haptic; completion stayed quiet.
    #expect(hapticLog.value == ["tap", "tap", "tap"])
  }

  @Test func startingClipBAutomaticallyPausesClipAAndPreservesResumePosition() async {
    let owner = AudioSessionOwner()
    let handles = HandleRecorder()
    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: .testValue,
      backend: fileBackend(handles),
      observesInterruptions: false
    )
    let keyA = key(for: clipA)
    let keyB = key(for: clipB)

    // Start clip A and advance to 6s of 20s.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 }
    handles.items[0].callbacks.onReady(20)
    handles.items[0].callbacks.onTimeUpdate(6, 20)
    #expect(controller.snapshot(for: keyA).isPlaying)

    // Start clip B -> clip A pauses immediately and preserves its position.
    controller.togglePlayPause(file: clipB, server: server, directory: directory)
    #expect(handles.items[0].pauseCount == 1)
    #expect(handles.items[0].teardownCount == 1)
    let pausedA = controller.snapshot(for: keyA)
    #expect(pausedA.phase == .paused)
    #expect(pausedA.elapsed == 6)
    #expect(pausedA.duration == 20)
    #expect(controller.snapshot(for: keyB).phase == .loading)

    await settle { handles.items.count == 2 }
    handles.items[1].callbacks.onReady(12)
    #expect(controller.snapshot(for: keyB).isPlaying)
    #expect(!controller.snapshot(for: keyA).isPlaying)

    // Switching back to clip A pauses clip B and seeks clip A back to 6s.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 3 }
    #expect(handles.items[1].pauseCount == 1)
    #expect(handles.items[2].seeks == [6])
  }

  @Test func joiningActiveCallOrDictationKeepsPlayAndRecordCategory() async throws {
    let owner = AudioSessionOwner()
    let callHolder = owner.holder {}
    try callHolder.activate {}
    defer { callHolder.release() }

    let sharedFlags = LockIsolated<[Bool]>([])
    let handles = HandleRecorder()
    let audio = MediaPlaybackAudio(
      activate: { shared in sharedFlags.withValue { $0.append(shared) } },
      deactivate: {},
      perform: { $0() },
      play: { _ in }
    )
    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: audio,
      backend: fileBackend(handles),
      observesInterruptions: false
    )

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 && handles.items[0].playCount == 1 }
    #expect(sharedFlags.value == [true])
    #expect(owner.activeCount == 2)

    // Pausing inline audio leaves the call's holder active.
    handles.items[0].callbacks.onReady(10)
    controller.pause()
    #expect(owner.activeCount == 1)
  }

  @Test func startingPeerAudioHolderPausesPlayingInlineAudio() async throws {
    let owner = AudioSessionOwner()
    let handles = HandleRecorder()
    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: .testValue,
      backend: fileBackend(handles),
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 && handles.items[0].playCount == 1 }
    handles.items[0].callbacks.onReady(14)
    handles.items[0].callbacks.onTimeUpdate(4, 14)
    #expect(owner.activeCount == 1)

    // A voice call or dictation claims the audio session -> inline audio pauses & yields.
    let dictationHolder = owner.holder {}
    try dictationHolder.activate {}
    defer { dictationHolder.release() }

    await settle { controller.snapshot(for: keyA).phase == .paused }
    #expect(handles.items[0].pauseCount == 1)
    #expect(controller.snapshot(for: keyA).elapsed == 4)
    #expect(owner.activeCount == 1)
  }

  @Test func streamingFailureFallsBackOnceToDownloadWhileNotFoundFailsImmediately() async {
    let allowStreamingCalls = LockIsolated<[Bool]>([])
    let handles = HandleRecorder()
    let dummyRequest = URLRequest(url: URL(string: "http://127.0.0.1:9/api/fs/read")!)

    let backend = InlineAudioPlayerBackend(
      resolve: { file, server, _, _, allowStreaming in
        allowStreamingCalls.withValue { $0.append(allowStreaming) }
        if allowStreaming {
          return .stream(request: dummyRequest, server: server, mime: "audio/wav", fileName: file.name)
        }
        return .file(URL(fileURLWithPath: "/tmp/\(file.name)"))
      },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )

    let controller = InlineAudioPlayerController(
      audioOwner: AudioSessionOwner(),
      audio: .testValue,
      backend: backend,
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    // Start streaming clip A, advance to 4s, fail with HTTP 200 range rejection -> fallback to download.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 }
    handles.items[0].callbacks.onReady(16)
    handles.items[0].callbacks.onTimeUpdate(4, 16)
    handles.items[0].callbacks.onFailed(.server(200))

    await settle { handles.items.count == 2 }
    #expect(allowStreamingCalls.value == [true, false])
    #expect(!handles.items[1].isStreaming)
    #expect(handles.items[1].seeks == [4])

    // Second failure (now non-streaming) transitions to `.failed` with sanitized message.
    handles.items[1].callbacks.onFailed(.server(500))
    let failedState = controller.snapshot(for: keyA)
    #expect(failedState.phase == .failed)
    #expect(failedState.errorMessage == "Couldn\u{2019}t play audio")
    #expect(allowStreamingCalls.value == [true, false])

    // Retrying a failed clip starts fresh; a 404 skips fallback immediately.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 3 }
    handles.items[2].callbacks.onFailed(.notFound)
    #expect(controller.snapshot(for: keyA).phase == .failed)
    #expect(allowStreamingCalls.value == [true, false, true])
  }

  @Test func loadFailureAndActivationFailureShowSanitizedError() async {
    let shouldFailResolve = LockIsolated(true)
    let handles = HandleRecorder()
    let backend = InlineAudioPlayerBackend(
      resolve: { file, _, _, _, _ in
        if shouldFailResolve.value {
          throw NSError(domain: "Secret", code: 42, userInfo: [NSLocalizedDescriptionKey: "raw internal path"])
        }
        return .file(URL(fileURLWithPath: "/tmp/\(file.name)"))
      },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )

    let audio = MediaPlaybackAudio(
      activate: { _ in throw NSError(domain: "AVAudioSession", code: -50) },
      deactivate: {},
      perform: { $0() },
      play: { _ in }
    )
    let owner = AudioSessionOwner()
    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: audio,
      backend: backend,
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { controller.snapshot(for: keyA).phase == .failed }
    #expect(controller.snapshot(for: keyA).errorMessage == "Couldn\u{2019}t play audio")
    #expect(owner.activeCount == 0)

    // Now resolve succeeds, but audio session activation throws.
    shouldFailResolve.setValue(false)
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { controller.snapshot(for: keyA).phase == .failed }
    #expect(handles.items.count == 1)
    #expect(handles.items[0].playCount == 0)
    #expect(controller.snapshot(for: keyA).errorMessage == "Couldn\u{2019}t play audio")
    #expect(owner.activeCount == 0)
  }

  @Test func scrubbingSuppressesPeriodicUpdatesCancelScrubClearsLockAndClampsSeek() async {
    let handles = HandleRecorder()
    let controller = InlineAudioPlayerController(
      audioOwner: AudioSessionOwner(),
      audio: .testValue,
      backend: fileBackend(handles),
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 }
    handles.items[0].callbacks.onReady(20)
    handles.items[0].callbacks.onTimeUpdate(4, 20)

    // Begin scrubbing: incoming periodic ticks are ignored while finger drags.
    controller.beginScrub(for: keyA)
    handles.items[0].callbacks.onTimeUpdate(8, 20)
    #expect(controller.snapshot(for: keyA).elapsed == 4)

    // Cancelling the scrub (gesture .cancelled/.failed or cell detach) clears scrubbingKey.
    controller.cancelScrub(for: keyA)
    handles.items[0].callbacks.onTimeUpdate(9, 20)
    #expect(controller.snapshot(for: keyA).elapsed == 9)

    // End scrubbing past 1.0 clamps to duration (20s).
    controller.beginScrub(for: keyA)
    controller.seek(toFraction: 1.4, for: keyA)
    #expect(controller.snapshot(for: keyA).elapsed == 20)
    #expect(handles.items[0].seeks == [20])

    // VoiceOver adjustable step decrements by 10% (2s for a 20s clip).
    controller.stepAccessibility(direction: .decrement, for: keyA)
    #expect(controller.snapshot(for: keyA).elapsed == 18)
    #expect(handles.items[0].seeks == [20, 18])

    // Negative seek clamps to 0.
    controller.seek(toFraction: -0.5, for: keyA)
    #expect(controller.snapshot(for: keyA).elapsed == 0)
    #expect(handles.items[0].seeks == [20, 18, 0])
  }

  @Test func interruptionRouteChangeExternalPauseBackgroundAndDeinitReleaseHolder() async {
    let center = NotificationCenter()
    let owner = AudioSessionOwner()
    let handles = HandleRecorder()
    var controller: InlineAudioPlayerController? = InlineAudioPlayerController(
      audioOwner: owner,
      audio: .testValue,
      backend: fileBackend(handles),
      notifications: center,
      observesInterruptions: true
    )
    let keyA = key(for: clipA)

    controller?.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 && handles.items[0].playCount == 1 }
    handles.items[0].callbacks.onReady(10)
    handles.items[0].callbacks.onTimeUpdate(3, 10)
    #expect(owner.activeCount == 1)

    // Audio interruption (.began) pauses and releases audio session holder.
    center.post(
      name: AVAudioSession.interruptionNotification,
      object: nil,
      userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
    )
    await settle { controller?.snapshot(for: keyA).phase == .paused }
    #expect(owner.activeCount == 0)

    // Resume, then plugging in headphones (.newDeviceAvailable) keeps playing.
    controller?.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items[0].playCount == 2 }
    center.post(
      name: AVAudioSession.routeChangeNotification,
      object: nil,
      userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue]
    )
    await Task.yield()
    await Task.yield()
    #expect(controller?.snapshot(for: keyA).phase == .playing)
    #expect(owner.activeCount == 1)

    // Unplugging headphones (.oldDeviceUnavailable) pauses and releases holder.
    center.post(
      name: AVAudioSession.routeChangeNotification,
      object: nil,
      userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]
    )
    await settle { controller?.snapshot(for: keyA).phase == .paused }
    #expect(owner.activeCount == 0)

    // Resume, then external pause (Control Center / AirPods / AVPlayer timeControlStatus) pauses.
    controller?.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items[0].playCount == 3 }
    handles.items[0].callbacks.onExternalPause()
    #expect(controller?.snapshot(for: keyA).phase == .paused)
    #expect(owner.activeCount == 0)

    // Resume, then app backgrounding pauses and releases holder.
    controller?.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items[0].playCount == 4 }
    center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    await settle { controller?.snapshot(for: keyA).phase == .paused }
    #expect(owner.activeCount == 0)

    // Resume then release controller -> nonisolated deinit cleans up holder and handle.
    controller?.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items[0].playCount == 5 }
    #expect(owner.activeCount == 1)
    let handle = handles.items[0]
    handles.items.removeAll()
    controller = nil
    #expect(owner.activeCount == 0)
    #expect(handle.nonisolatedTeardownCount.value == 1)
  }

  @Test func staleActivationTokenAfterPauseResumeDoesNotStartOrFailPlayback() async {
    let owner = AudioSessionOwner()
    let queued = LockIsolated<[@Sendable () -> Void]>([])
    let attempt = LockIsolated(0)
    let handles = HandleRecorder()

    let audio = MediaPlaybackAudio(
      activate: { _ in
        let current = attempt.withValue { value -> Int in
          value += 1
          return value
        }
        // First activation (stale) succeeds; second activation (resumed) succeeds.
        if current == 1 { return }
      },
      deactivate: {},
      perform: { work in queued.withValue { $0.append(work) } },
      play: { _ in }
    )
    let controller = InlineAudioPlayerController(
      audioOwner: owner,
      audio: audio,
      backend: fileBackend(handles),
      observesInterruptions: false
    )
    let keyA = key(for: clipA)

    // 1. Start playing -> handle attaches, activation #1 is queued on background queue.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 && queued.value.count == 1 }
    handles.items[0].callbacks.onReady(12)
    #expect(controller.snapshot(for: keyA).phase == .playing)

    let activation1 = queued.withValue { $0.removeFirst() }

    // 2. User pauses before activation #1 runs, then resumes immediately (queues activation #2).
    controller.pause()
    #expect(controller.snapshot(for: keyA).phase == .paused)
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    #expect(controller.snapshot(for: keyA).phase == .playing)

    // Run queued release from pause, plus stale activation #1 (whose holder was already released).
    let pendingBeforeResume = queued.withValue { items -> [@Sendable () -> Void] in
      let all = items
      items.removeAll()
      return all
    }
    // Activation #1 was popped earlier; the last item in pendingBeforeResume is activation #2.
    let activation2 = pendingBeforeResume.last!
    for releaseWork in pendingBeforeResume.dropLast() { releaseWork() }

    // Run stale activation #1: even though it throws CancellationError (holder released),
    // the stale token guard must neither call play() nor fail the resumed clip!
    activation1()
    await Task.yield()
    await Task.yield()
    #expect(handles.items[0].playCount == 0)
    #expect(controller.snapshot(for: keyA).phase == .playing)

    // Now run live activation #2 -> starts playback exactly once.
    activation2()
    await settle { handles.items[0].playCount == 1 }
    #expect(handles.items[0].playCount == 1)
    #expect(owner.activeCount == 1)

    // 3. Stale-success case: pause, resume (activation #3 succeeds off-main before its
    // MainActor hop runs), then pause + resume again (activation #4) synchronously.
    controller.pause()
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    let batch3 = queued.withValue { items -> [@Sendable () -> Void] in
      let all = items; items.removeAll(); return all
    }
    for work in batch3 { work() } // runs release2 + activation3 (succeeds, queues MainActor Task)
    controller.pause()
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    let batch4 = queued.withValue { items -> [@Sendable () -> Void] in
      let all = items; items.removeAll(); return all
    }

    // Drain activation #3's MainActor hop: stale token must NOT call play()!
    await Task.yield()
    await Task.yield()
    #expect(handles.items[0].playCount == 1)

    // Drain queued releases (including stale holder #3 release) and live activation #4.
    let extraReleases = queued.withValue { items -> [@Sendable () -> Void] in
      let all = items; items.removeAll(); return all
    }
    for work in extraReleases { work() }
    for work in batch4 { work() }
    await settle { handles.items[0].playCount == 2 }
    #expect(handles.items[0].playCount == 2)
    #expect(owner.activeCount == 1)
  }

  @Test func identicalDurationTicksDoNotInvalidateInactiveAudioCardObservation() async {
    let handles = HandleRecorder()
    let controller = InlineAudioPlayerController(
      audioOwner: AudioSessionOwner(),
      audio: .testValue,
      backend: fileBackend(handles),
      observesInterruptions: false
    )
    let keyB = key(for: clipB)

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 }
    handles.items[0].callbacks.onReady(16)

    let invalidated = LockIsolated(false)
    withObservationTracking {
      _ = controller.snapshot(for: keyB)
    } onChange: {
      invalidated.setValue(true)
    }

    // Repeated 20 Hz ticks with unchanged duration must NOT wake inactive clip B.
    for tick in [1.0, 2.0, 3.0, 4.0, 5.0] {
      handles.items[0].callbacks.onTimeUpdate(tick, 16)
    }
    #expect(!invalidated.value)
  }

  @Test func fallbackPathsProviderRunsLazilyOnlyForRelativeAudioPaths() async {
    let handles = HandleRecorder()
    let providerCalls = LockIsolated(0)
    let receivedFallbacks = LockIsolated<[[String]]>([])
    let backend = InlineAudioPlayerBackend(
      resolve: { file, _, _, fallbackPaths, _ in
        receivedFallbacks.withValue { $0.append(fallbackPaths) }
        return .file(URL(fileURLWithPath: "/tmp/\(file.name)"))
      },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )
    let controller = InlineAudioPlayerController(
      audioOwner: AudioSessionOwner(),
      audio: .testValue,
      backend: backend,
      observesInterruptions: false
    )
    controller.fallbackPathsProvider = {
      providerCalls.withValue { $0 += 1 }
      return ["/Users/kit/project/sub/a.wav"]
    }

    // Relative path invokes provider and forwards fallback candidates.
    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { handles.items.count == 1 }
    #expect(providerCalls.value == 1)
    #expect(receivedFallbacks.value == [["/Users/kit/project/sub/a.wav"]])

    // Absolute path skips provider completely.
    let absolute = AgentFileReference(path: "/Users/kit/project/direct.wav")
    controller.togglePlayPause(file: absolute, server: server, directory: directory)
    await settle { handles.items.count == 2 }
    #expect(providerCalls.value == 1)
    #expect(receivedFallbacks.value == [["/Users/kit/project/sub/a.wav"], []])
  }

  @Test func staleLoadCancelledByClipSwitchCannotHijackActiveClip() async {
    let continuations = LockIsolated<[String: CheckedContinuation<InlineAudioSource, Error>]>([:])
    let handles = HandleRecorder()
    let backend = InlineAudioPlayerBackend(
      resolve: { file, _, _, _, _ in
        try await withCheckedThrowingContinuation { continuation in
          continuations.withValue { $0[file.name] = continuation }
        }
      },
      makePlayer: { source, _, callbacks in
        handles.record(source: source, callbacks: callbacks)
      }
    )
    let controller = InlineAudioPlayerController(
      audioOwner: AudioSessionOwner(),
      audio: .testValue,
      backend: backend,
      observesInterruptions: false
    )
    let keyA = key(for: clipA)
    let keyB = key(for: clipB)

    controller.togglePlayPause(file: clipA, server: server, directory: directory)
    await settle { continuations.value["a.wav"] != nil }

    // Switch to clip B before clip A finishes resolving.
    controller.togglePlayPause(file: clipB, server: server, directory: directory)
    await settle { continuations.value["b.mp3"] != nil }

    // Late resolution of clip A is ignored.
    let staleA = continuations.withValue { $0.removeValue(forKey: "a.wav") }
    staleA?.resume(returning: .file(URL(fileURLWithPath: "/tmp/a.wav")))
    await Task.yield()
    await Task.yield()
    #expect(handles.items.isEmpty)
    #expect(controller.activeKey == keyB)
    #expect(controller.snapshot(for: keyA).phase == .idle)

    // Clip B resolves and plays normally.
    let readyB = continuations.withValue { $0.removeValue(forKey: "b.mp3") }
    readyB?.resume(returning: .file(URL(fileURLWithPath: "/tmp/b.mp3")))
    await settle { handles.items.count == 1 }
    #expect(handles.items[0].path == "b.mp3")
  }

  @Test func openingFullscreenFilePlaybackPausesInlineAudio() {
    let pauseCalls = LockIsolated(0)
    let playback = withDependencies {
      $0.audioSessionOwner = AudioSessionOwner()
      $0.inlineAudioPlayer = InlineAudioPlayerClient(
        controller: { InlineAudioPlayerController(observesInterruptions: false) },
        pause: { pauseCalls.withValue { $0 += 1 } }
      )
    } operation: {
      FilePlayback(player: AVPlayer())
    }
    _ = playback
    #expect(pauseCalls.value == 1)
  }
}