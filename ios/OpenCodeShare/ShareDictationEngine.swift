import UIKit

#if APP_STORE

@MainActor
final class ShareDictationEngine {
  init(hostView _: UIView? = nil) {}
  var client: ShareDictationClient { .noop }
}

#else

import AVFAudio
import CoreMedia
import Foundation
import os
import Speech
import Synchronization

/// Live on-device Share Sheet dictation (`OpenCodeShare`):
/// checks extension memory headroom, captures mono PCM via `ShareDirectAudioCapture`
/// with automatic fallback to `ShareWebAudioCapture` when the host app or iOS blocks
/// extension `AVAudioSession` recording, and streams live partial and final transcripts
/// from iOS 26's on-device `SpeechAnalyzer`.
@MainActor
final class ShareDictationEngine {
  /// Minimum free headroom below the ~120 MB extension ceiling required to start:
  /// the speech model and capture, plus the bar's scope (one small `MTKView`,
  /// about 1.5 MB of drawables while recording, none once it's gone).
  nonisolated static let startHeadroomBytes = 32 * 1_048_576
  /// Floor while streaming: below this, capture stops cleanly and finalizes what was heard.
  nonisolated static let streamingFloorBytes = 12 * 1_048_576
  /// If `AVAudioEngine` produces no buffers within this window, fall back to WebKit capture.
  fileprivate static let directAudioWatchdog: Duration = .milliseconds(750)

  private weak var hostView: UIView?
  private var activeRun: Run?

  init(hostView: UIView? = nil) {
    self.hostView = hostView
  }

  var client: ShareDictationClient {
    ShareDictationClient(
      start: { [weak self] id, levels in
        guard let self else { return AsyncThrowingStream { $0.finish() } }
        return self.start(id: id, levels: levels)
      },
      stop: { [weak self] id in
        await self?.stop(id: id)
      },
      cancel: { [weak self] id in
        self?.cancel(id: id)
      }
    )
  }

  private func start(id: Int, levels: DictationLevels) -> AsyncThrowingStream<ShareDictationEvent, Error> {
    if let previous = activeRun {
      activeRun = nil
      previous.cancelNow()
    }
    let (stream, continuation) = AsyncThrowingStream<ShareDictationEvent, Error>.makeStream()
    let run = Run(id: id, hostView: hostView, levels: levels, continuation: continuation)
    activeRun = run
    continuation.onTermination = { [weak self, weak run] termination in
      Task { @MainActor in
        if let self, self.activeRun === run { self.activeRun = nil }
        if case .cancelled = termination {
          run?.cancelNow()
        }
      }
    }
    run.begin()
    return stream
  }

  private func stop(id: Int) async {
    guard let run = activeRun, run.id == id else { return }
    await run.stop()
  }

  private func cancel(id: Int) {
    guard let run = activeRun, run.id == id else { return }
    activeRun = nil
    run.cancelNow()
  }
}

// MARK: - Single Recording Lifecycle

@MainActor
private final class Run {
  let id: Int
  private weak var hostView: UIView?
  private let levels: DictationLevels
  private let continuation: AsyncThrowingStream<ShareDictationEvent, Error>.Continuation
  private let audioBuffer = ShareAudioStreamBuffer()
  private let speech = ShareSpeechSession()

  private var directCapture: ShareDirectAudioCapture.Running?
  private var webCapture: ShareWebAudioCapture?
  private var webAudioLease: Int?
  private var watchdogTask: Task<Void, Never>?
  private var startTask: Task<Void, Never>?
  private var speechTask: Task<Void, Never>?
  private var memoryObserver: (any NSObjectProtocol)?
  private var otherAudioAtStart = false
  private var sawAudio = false
  private var stopping = false
  private var finished = false

#if DEBUG
  private var labTask: Task<Void, Never>?
  private var labWords: String?
#endif

  init(
    id: Int,
    hostView: UIView?,
    levels: DictationLevels,
    continuation: AsyncThrowingStream<ShareDictationEvent, Error>.Continuation
  ) {
    self.id = id
    self.hostView = hostView
    self.levels = levels
    self.continuation = continuation
  }

  func begin() {
#if DEBUG
    if let script = ShareDictationSettings.labScript() {
      beginLabScript(script)
      return
    }
#endif
    let headroom = os_proc_available_memory()
    guard headroom == 0 || headroom >= ShareDictationEngine.startHeadroomBytes else {
      fail(ShareDictationError.lowMemory)
      return
    }

    memoryObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, !self.stopping, !self.finished else { return }
        Task { await self.stop() }
      }
    }

    startTask = Task { [weak self] in
      guard let self else { return }
      let permitted: Bool = switch AVAudioApplication.shared.recordPermission {
      case .granted: true
      case .denied: false
      case .undetermined: await AVAudioApplication.requestRecordPermission()
      @unknown default: false
      }
      guard !Task.isCancelled, !self.stopping, !self.finished else { return }
      guard permitted else {
        self.fail(ShareDictationError.microphoneDenied)
        return
      }

      self.startSpeechPipeline()
      await self.startAudioCapture()
    }
  }

  func stop() async {
    guard !finished, !stopping else { return }
    stopping = true
    watchdogTask?.cancel()
    watchdogTask = nil
    let pendingStart = startTask
    startTask?.cancel()
    startTask = nil
    await pendingStart?.value
    guard !finished else { return }

#if DEBUG
    if labTask != nil {
      labTask?.cancel()
      labTask = nil
      if let labWords { continuation.yield(.transcript(labWords)) }
      finishStream()
      return
    }
#endif

    // Keep `directCapture` and `webCapture` stored until their async stop finishes
    // so an intervening `cancelNow()` can immediately tear down WebKit and audio.
    if let direct = directCapture {
      await direct.stop()
      if directCapture === direct { directCapture = nil }
    }
    if let web = webCapture {
      await web.stopAndTearDown()
      if webCapture === web {
        webCapture = nil
        resumeOtherAudioIfNeeded()
      }
    }
    guard !finished else { return }
    audioBuffer.end()
    await speech.finish()
    await speechTask?.value
    finishStream()
  }

  /// Synchronous `@MainActor` cancellation so dismissing `ShareViewController` tears down
  /// WebKit and audio capture immediately, even if `ShareViewController` deallocates right after.
  func cancelNow() {
    guard !finished else { return }
    let speech = abortCaptureResources()
    Task { await speech.cancel() }
    continuation.finish()
  }

  // MARK: Capture Startup & Automatic WebKit Fallback

  private func startAudioCapture() async {
    guard !stopping, !finished else { return }
    let bufferSink = audioBuffer
    let attempt = await ShareDirectAudioCapture.start(
      into: bufferSink,
      levels: levels,
      streamingFloorBytes: ShareDictationEngine.streamingFloorBytes,
      onFirstAudio: { [weak self] in
        Task { @MainActor [weak self] in
          self?.noteAudioArrived()
        }
      },
      onLowMemory: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, !self.stopping, !self.finished else { return }
          await self.stop()
        }
      },
      onInterrupted: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, !self.stopping, !self.finished else { return }
          await self.stop()
        }
      }
    )

    guard !stopping, !finished else {
      if case let .success(running) = attempt.result { running.stopNow() }
      return
    }
    otherAudioAtStart = attempt.otherAudioAtStart

    switch attempt.result {
    case let .success(running):
      directCapture = running
      // Extensions over host media apps can occasionally open an AVAudioEngine tap that
      // delivers zero frames; switch to WebKit getUserMedia if no audio arrives promptly.
      watchdogTask = Task { [weak self] in
        try? await Task.sleep(for: ShareDictationEngine.directAudioWatchdog)
        guard !Task.isCancelled, let self, !self.sawAudio, !self.stopping, !self.finished,
              self.hostView != nil else { return }
        if let stalled = self.directCapture {
          self.directCapture = nil
          await stalled.stop()
        }
        guard !self.stopping, !self.finished else { return }
        self.startWebCaptureFallback()
      }
    case .failure:
      startWebCaptureFallback()
    }
  }

  private func startWebCaptureFallback() {
    guard !stopping, !finished else { return }
    guard let hostView else {
      fail(ShareDictationError.audioUnavailable)
      return
    }
    let headroom = os_proc_available_memory()
    guard headroom == 0 || headroom >= ShareDictationEngine.streamingFloorBytes else {
      fail(ShareDictationError.lowMemory)
      return
    }

    webAudioLease = ShareDirectAudioCapture.allowHapticsWhileRecording()

    let capture = ShareWebAudioCapture(host: hostView)
    webCapture = capture
    capture.onEvent = { [weak self] event in
      guard let self, !self.finished else { return }
      switch event {
      case let .pcm(pcmBuffer):
        self.audioBuffer.append(pcmBuffer, ownsMemory: true)
        if !self.stopping {
          self.levels.update(pcmBuffer)
          self.noteAudioArrived()
          let available = os_proc_available_memory()
          if available > 0, available < ShareDictationEngine.streamingFloorBytes {
            Task { await self.stop() }
          }
        }
      case let .failed(reason):
        let lower = reason.lowercased()
        let error: ShareDictationError = if lower.contains("notallowed") || lower.contains("permission") {
          .microphoneDenied
        } else {
          .audioUnavailable
        }
        self.fail(error)
      case .processTerminated:
        if self.sawAudio {
          Task { await self.stop() }
        } else {
          self.fail(ShareDictationError.audioUnavailable)
        }
      }
    }
    capture.start()
  }

  private func noteAudioArrived() {
    guard !finished, !stopping, !sawAudio else { return }
    // Ready once the mic is actually heard: until then (a tap that delivers
    // nothing, the WebKit fallback booting) letting go of a hold locks
    // hands-free instead of sending without the words.
    sawAudio = true
    watchdogTask?.cancel()
    watchdogTask = nil
    continuation.yield(.ready)
  }

  private func startSpeechPipeline() {
    let bufferSink = audioBuffer
    let speech = speech
    speechTask = Task { [weak self] in
      do {
        let transcripts = try await speech.start(input: bufferSink)
        for try await text in transcripts {
          guard let self, !self.finished else { return }
          self.continuation.yield(.transcript(text))
        }
      } catch {
        guard let self, !self.finished else { return }
        if error is CancellationError {
          if !self.stopping {
            self.fail(ShareDictationError.audioUnavailable)
          }
        } else {
          self.fail(error)
        }
      }
    }
  }

  private func resumeOtherAudioIfNeeded() {
    let lease = webAudioLease
    webAudioLease = nil
    guard otherAudioAtStart, let lease else {
      otherAudioAtStart = false
      return
    }
    otherAudioAtStart = false
    ShareDirectAudioCapture.notifyOthersAfterWebCapture(lease: lease)
  }

  private func fail(_ error: Error) {
    guard !finished else { return }
    let speech = abortCaptureResources()
    Task { await speech.cancel() }
    continuation.finish(throwing: error)
  }

  private func abortCaptureResources() -> ShareSpeechSession {
    finished = true
    stopping = true
    tearDownObserversAndTasks(cancelSpeechTask: true)
    let direct = directCapture
    directCapture = nil
    direct?.stopNow()
    let web = webCapture
    webCapture = nil
    web?.tearDown()
    resumeOtherAudioIfNeeded()
    audioBuffer.discard()
    return speech
  }

  private func finishStream() {
    guard !finished else { return }
    finished = true
    tearDownObserversAndTasks(cancelSpeechTask: false)
    speechTask = nil
    continuation.finish()
  }

  private func tearDownObserversAndTasks(cancelSpeechTask: Bool) {
#if DEBUG
    labTask?.cancel()
    labTask = nil
#endif
    watchdogTask?.cancel()
    watchdogTask = nil
    startTask?.cancel()
    startTask = nil
    if cancelSpeechTask {
      speechTask?.cancel()
      speechTask = nil
    }
    if let memoryObserver {
      NotificationCenter.default.removeObserver(memoryObserver)
      self.memoryObserver = nil
    }
  }

#if DEBUG
  private func beginLabScript(_ script: String) {
    labWords = script
    continuation.yield(.ready)
    let words = script.split(separator: " ").map(String.init)
    labTask = Task { [weak self] in
      for index in words.indices {
        try? await Task.sleep(for: .milliseconds(index == 0 ? 220 : 120))
        guard !Task.isCancelled, let self, !self.finished else { return }
        let syntheticLevel: Float = 0.35 + Float((index * 37) % 45) / 100
        self.continuation.yield(.level(syntheticLevel))
        self.continuation.yield(.transcript(words[...index].joined(separator: " ")))
      }
      try? await Task.sleep(for: .milliseconds(160))
      guard !Task.isCancelled, let self, !self.finished else { return }
      self.continuation.yield(.level(0.08))
    }
  }
#endif
}

// MARK: - SpeechAnalyzer Connection

nonisolated private extension ShareAudioStreamBuffer {
  func connect(
    targetFormat: AVAudioFormat,
    continuation: AsyncStream<AnalyzerInput>.Continuation
  ) -> Bool {
    let converter = ShareAudioBufferConverter(targetFormat: targetFormat)
    let timescale = CMTimeScale(converter?.targetFormat.sampleRate ?? 16_000)
    let fedFrames = Mutex<AVAudioFramePosition>(0)
    return connect(
      converter: converter,
      deliver: { converted in
        let startFrame = fedFrames.withLock { frames in
          defer { frames += AVAudioFramePosition(converted.frameLength) }
          return frames
        }
        let start = CMTime(value: startFrame, timescale: timescale)
        continuation.yield(AnalyzerInput(buffer: converted, bufferStartTime: start))
      },
      finish: { continuation.finish() }
    )
  }
}

// MARK: - On-Device SpeechAnalyzer Session

private actor ShareSpeechSession {
  private enum SelectedModule {
    case speech(SpeechTranscriber)
    case dictation(DictationTranscriber)

    var modules: [any SpeechModule] {
      switch self {
      case let .speech(module): [module]
      case let .dictation(module): [module]
      }
    }

    var selectedLocales: [Locale] {
      switch self {
      case let .speech(module): module.selectedLocales
      case let .dictation(module): module.selectedLocales
      }
    }
  }

  private var analyzer: SpeechAnalyzer?
  private var finishRequested = false
  private var finalized = false
  private var cancelled = false

  func start(input: ShareAudioStreamBuffer) async throws -> AsyncThrowingStream<String, Error> {
    try checkLive(input)
    let selected = try await Self.selectTranscriber()
    try checkLive(input)

    try await Self.ensureAssetsInstalled(for: selected)
    try checkLive(input)

    guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: selected.modules) else {
      throw ShareDictationError.audioUnavailable
    }
    try checkLive(input)

    let created = SpeechAnalyzer(
      modules: selected.modules,
      options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
    )
    do {
      try await created.prepareToAnalyze(in: format)
      try checkLive(input)

      let (sequence, builder) = AsyncStream<AnalyzerInput>.makeStream()
      guard input.connect(targetFormat: format, continuation: builder) else {
        throw CancellationError()
      }
      try await created.start(inputSequence: sequence)
      try checkLive(input)
    } catch {
      await created.cancelAndFinishNow()
      throw error
    }
    analyzer = created

    let stream = AsyncThrowingStream<String, Error> { continuation in
      let reader = Task {
        var accumulator = ShareTranscriptAccumulator()
        do {
          switch selected {
          case let .speech(transcriber):
            for try await result in transcriber.results {
              let text = accumulator.apply(String(result.text.characters), isFinal: result.isFinal)
              continuation.yield(text)
            }
          case let .dictation(transcriber):
            for try await result in transcriber.results {
              let text = accumulator.apply(String(result.text.characters), isFinal: result.isFinal)
              continuation.yield(text)
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in reader.cancel() }
    }

    if finishRequested {
      Task { await self.finalizeIfNeeded() }
    }
    return stream
  }

  func finish() async {
    finishRequested = true
    await finalizeIfNeeded()
  }

  private func finalizeIfNeeded() async {
    guard finishRequested, !finalized, !cancelled, let current = analyzer else { return }
    finalized = true
    do {
      try await current.finalizeAndFinishThroughEndOfInput()
    } catch {
      await current.cancelAndFinishNow()
    }
    if analyzer === current { analyzer = nil }
  }

  func cancel() async {
    cancelled = true
    guard let current = analyzer else { return }
    analyzer = nil
    await current.cancelAndFinishNow()
  }

  private func checkLive(_ input: ShareAudioStreamBuffer) throws {
    if cancelled || input.isDiscarded || Task.isCancelled {
      throw CancellationError()
    }
  }

  private static func selectTranscriber() async throws -> SelectedModule {
    let candidates = Locale.preferredLanguages.map(Locale.init(identifier:)) + [Locale.current]

    let speechSupported = await SpeechTranscriber.supportedLocales
    if let matched = matchLocale(in: speechSupported, candidates: candidates) {
      return .speech(makeSpeechTranscriber(locale: matched))
    }

    let dictationSupported = await DictationTranscriber.supportedLocales
    if let matched = matchLocale(in: dictationSupported, candidates: candidates) {
      return .dictation(DictationTranscriber(locale: matched, preset: .progressiveLongDictation))
    }

    if let english = speechSupported.first(where: { $0.identifier(.bcp47) == "en-US" }) {
      return .speech(makeSpeechTranscriber(locale: english))
    }
    throw ShareDictationError.localeUnsupported
  }

  private static func matchLocale(in supported: [Locale], candidates: [Locale]) -> Locale? {
    for candidate in candidates {
      if let exact = supported.first(where: { $0.identifier(.bcp47) == candidate.identifier(.bcp47) }) {
        return exact
      }
      if let languageCode = candidate.language.languageCode,
         let sameLanguage = supported.first(where: { $0.language.languageCode == languageCode }) {
        return sameLanguage
      }
    }
    return nil
  }

  private static func makeSpeechTranscriber(locale: Locale) -> SpeechTranscriber {
    SpeechTranscriber(
      locale: locale,
      transcriptionOptions: [],
      reportingOptions: [.volatileResults, .fastResults],
      attributeOptions: []
    )
  }

  private static func ensureAssetsInstalled(for selected: SelectedModule) async throws {
    let needed = Set(selected.selectedLocales.map { $0.identifier(.bcp47) })
    let reserved = await AssetInventory.reservedLocales
    if reserved.count >= AssetInventory.maximumReservedLocales {
      for locale in reserved where !needed.contains(locale.identifier(.bcp47)) {
        _ = await AssetInventory.release(reservedLocale: locale)
      }
    }
    if let installation = try await AssetInventory.assetInstallationRequest(supporting: selected.modules) {
      try await installation.downloadAndInstall()
    }
  }
}

#endif