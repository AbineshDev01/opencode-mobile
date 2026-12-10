import AVFoundation
import Combine
import Dependencies
import Foundation
import SwiftUI
import UIKit

// MARK: - Playback backend

/// Where an inline audio clip reads its bytes once resolved against the server.
nonisolated enum InlineAudioSource: Sendable {
  case stream(request: URLRequest, server: OpenCodeServer, mime: String?, fileName: String)
  case file(URL)
}

/// Active player instance owned by `InlineAudioPlayerController`. Faked in unit tests
/// so playback state transitions can be verified without audio hardware or timers.
@MainActor
protocol InlineAudioPlayerHandle: AnyObject, Sendable {
  var isStreaming: Bool { get }
  var nonisolatedTeardown: @Sendable () -> Void { get }
  func play()
  func pause()
  func seek(to seconds: TimeInterval)
  func teardown()
}

extension InlineAudioPlayerHandle {
  var nonisolatedTeardown: @Sendable () -> Void { {} }
}

/// Callbacks delivered back to `InlineAudioPlayerController` on the main actor.
nonisolated struct InlineAudioPlayerCallbacks: Sendable {
  var onReady: @MainActor @Sendable (_ duration: TimeInterval?) -> Void
  var onTimeUpdate: @MainActor @Sendable (_ elapsed: TimeInterval, _ duration: TimeInterval?) -> Void
  var onExternalPause: @MainActor @Sendable () -> Void = {}
  var onEnded: @MainActor @Sendable () -> Void
  var onFailed: @MainActor @Sendable (_ error: AgentFileError?) -> Void
}

/// Injectable resolution and player factory for `InlineAudioPlayerController`.
nonisolated struct InlineAudioPlayerBackend: Sendable {
  var resolve: @Sendable (
    _ file: AgentFileReference,
    _ server: OpenCodeServer,
    _ directory: String?,
    _ fallbackPaths: [String],
    _ allowStreaming: Bool
  ) async throws -> InlineAudioSource

  var makePlayer: @MainActor @Sendable (
    _ source: InlineAudioSource,
    _ audio: MediaPlaybackAudio,
    _ callbacks: InlineAudioPlayerCallbacks
  ) throws -> any InlineAudioPlayerHandle

  static let live = Self(
    resolve: { file, server, directory, fallbackPaths, allowStreaming in
      try await resolveLive(
        file: file,
        server: server,
        directory: directory,
        fallbackPaths: fallbackPaths,
        allowStreaming: allowStreaming
      )
    },
    makePlayer: { source, audio, callbacks in
      try AVInlineAudioHandle(source: source, audio: audio, callbacks: callbacks)
    }
  )

  /// Reuses `ViewerFile`'s tilde expansion, 404 relative tool-target + `/api/fs/find`
  /// fallback, 206 range streaming, and `Caches/AgentFiles/` conditional download.
  private static func resolveLive(
    file: AgentFileReference,
    server: OpenCodeServer,
    directory: String?,
    fallbackPaths: [String],
    allowStreaming: Bool
  ) async throws -> InlineAudioSource {
    @Dependency(\.openCodeClient) var client
    let initial = ViewerFile(reference: file, directory: directory, fallbackPaths: fallbackPaths)
    let (expanded, initialRequest) = try await initial.resolveRequest(server: server, client: client)
    let (probedFile, request, probe) = try await expanded.probeWithFallback(
      request: initialRequest,
      server: server,
      client: client
    )
    try Task.checkCancellation()

    if allowStreaming, probe.supportsRanges {
      return .stream(request: request, server: server, mime: probe.mime, fileName: file.name)
    }
    if let size = probe.size, size > AgentFileLoader.confirmationBytes {
      AppLog.network.notice("Inline audio skipped large non-streaming download: bytes=\(size)")
      throw AgentFileError.unreadable
    }
    let localURL = try await probedFile.download(server: server, progress: { _, _ in })
    try Task.checkCancellation()
    return .file(localURL)
  }
}

/// Live `AVPlayer` handle backed by `StreamingFileLoader` or a cached file URL.
@MainActor
private final class AVInlineAudioHandle: InlineAudioPlayerHandle {
  private nonisolated final class Teardown: @unchecked Sendable {
    private let lock = NSLock()
    private let player: AVPlayer
    private var loader: StreamingFileLoader?
    private var timeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    private var observations = Set<AnyCancellable>()
    private var isTornDown = false

    init(player: AVPlayer, loader: StreamingFileLoader?) {
      self.player = player
      self.loader = loader
    }

    func install(
      timeObserver: Any,
      endObserver: any NSObjectProtocol,
      observations: Set<AnyCancellable>
    ) {
      let alreadyTornDown: Bool = lock.withLock {
        if isTornDown { return true }
        self.timeObserver = timeObserver
        self.endObserver = endObserver
        self.observations = observations
        return false
      }
      if alreadyTornDown {
        player.removeTimeObserver(timeObserver)
        NotificationCenter.default.removeObserver(endObserver)
      }
    }

    func teardown() {
      let resources: (Any?, (any NSObjectProtocol)?, Set<AnyCancellable>, StreamingFileLoader?)? = lock.withLock {
        guard !isTornDown else { return nil }
        isTornDown = true
        let snapshot = (timeObserver, endObserver, observations, loader)
        timeObserver = nil
        endObserver = nil
        observations = []
        loader = nil
        return snapshot
      }
      guard let (token, endObserver, observations, loader) = resources else { return }
      player.pause()
      if let token { player.removeTimeObserver(token) }
      if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
      _ = observations
      player.replaceCurrentItem(with: nil)
      loader?.invalidate()
    }
  }

  let isStreaming: Bool
  private let player: AVPlayer
  private let item: AVPlayerItem
  private let loader: StreamingFileLoader?
  private let audio: MediaPlaybackAudio
  private let callbacks: InlineAudioPlayerCallbacks
  private let cleanup: Teardown
  private var didReportReady = false
  private var didReportFailure = false
  private var expectsPlaying = false
  private var hasStartedPlaying = false
  private var isTornDown = false

  var nonisolatedTeardown: @Sendable () -> Void {
    { [cleanup] in cleanup.teardown() }
  }

  init(
    source: InlineAudioSource,
    audio: MediaPlaybackAudio,
    callbacks: InlineAudioPlayerCallbacks
  ) throws {
    let createdLoader: StreamingFileLoader?
    let createdItem: AVPlayerItem
    switch source {
    case let .stream(request, server, mime, fileName):
      let streamLoader = StreamingFileLoader(request: request, server: server, mime: mime, fileName: fileName)
      guard let asset = streamLoader.makeAsset() else {
        streamLoader.invalidate()
        throw AgentFileError.unreadable
      }
      createdLoader = streamLoader
      createdItem = AVPlayerItem(asset: asset)
      isStreaming = true
    case let .file(url):
      createdLoader = nil
      createdItem = AVPlayerItem(url: url)
      isStreaming = false
    }

    let createdPlayer = AVPlayer(playerItem: createdItem)
    self.player = createdPlayer
    self.item = createdItem
    self.loader = createdLoader
    self.audio = audio
    self.callbacks = callbacks
    self.cleanup = Teardown(player: createdPlayer, loader: createdLoader)

    var observations = Set<AnyCancellable>()
    createdItem.publisher(for: \.status)
      .sink { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          self?.handleStatusChange()
        }
      }
      .store(in: &observations)

    createdItem.publisher(for: \.duration)
      .sink { @Sendable [weak self] duration in
        guard let valid = Self.validDuration(of: duration) else { return }
        Task { @MainActor [weak self] in
          self?.handleDuration(valid)
        }
      }
      .store(in: &observations)

    createdPlayer.publisher(for: \.timeControlStatus)
      .sink { @Sendable [weak self] status in
        Task { @MainActor [weak self] in
          self?.handleTimeControlStatus(status)
        }
      }
      .store(in: &observations)

    let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
    let timeToken = createdPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { @Sendable [weak self] time in
      let seconds = time.seconds
      Task { @MainActor [weak self] in
        self?.handlePeriodicTime(seconds)
      }
    }

    let endObserver = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.didPlayToEndTimeNotification,
      object: createdItem,
      queue: nil
    ) { @Sendable [weak self] _ in
      Task { @MainActor [weak self] in
        self?.handleEnded()
      }
    }

    cleanup.install(timeObserver: timeToken, endObserver: endObserver, observations: observations)
  }

  // Explicit and nonisolated (swiftlang/swift#88036).
  nonisolated deinit {
    cleanup.teardown()
  }

  func play() {
    guard !isTornDown else { return }
    expectsPlaying = true
    audio.play(player)
  }

  func pause() {
    guard !isTornDown else { return }
    expectsPlaying = false
    hasStartedPlaying = false
    player.pause()
  }

  func seek(to seconds: TimeInterval) {
    guard !isTornDown, seconds.isFinite else { return }
    let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  func teardown() {
    guard !isTornDown else { return }
    isTornDown = true
    expectsPlaying = false
    hasStartedPlaying = false
    cleanup.teardown()
  }

  private func handleStatusChange() {
    guard !isTornDown else { return }
    switch item.status {
    case .readyToPlay:
      guard !didReportReady else { return }
      didReportReady = true
      callbacks.onReady(Self.validDuration(of: item.duration))
    case .failed:
      guard !didReportFailure else { return }
      didReportFailure = true
      expectsPlaying = false
      hasStartedPlaying = false
      let fileError = FilePlayback.playbackFailure(
        itemError: item.error,
        loader: loader,
        logPrefix: "Inline audio playback failed"
      )
      callbacks.onFailed(fileError)
    case .unknown:
      break
    @unknown default:
      break
    }
  }

  private func handleTimeControlStatus(_ status: AVPlayer.TimeControlStatus) {
    guard !isTornDown, !didReportFailure else { return }
    switch status {
    case .playing:
      hasStartedPlaying = true
    case .paused:
      // Detect external pauses (Control Center, AirPods, system route pause, other app)
      // while letting `didPlayToEndTimeNotification` handle natural end-of-item.
      guard expectsPlaying, hasStartedPlaying, !isAtEndOfItem() else { return }
      expectsPlaying = false
      hasStartedPlaying = false
      callbacks.onExternalPause()
    case .waitingToPlayAtSpecifiedRate:
      break
    @unknown default:
      break
    }
  }

  private func isAtEndOfItem() -> Bool {
    guard let duration = Self.validDuration(of: item.duration) else { return false }
    let elapsed = player.currentTime().seconds
    return elapsed.isFinite && elapsed >= max(0, duration - 0.15)
  }

  private func handleDuration(_ seconds: TimeInterval) {
    guard !isTornDown else { return }
    let elapsed = player.currentTime().seconds
    callbacks.onTimeUpdate(elapsed.isFinite ? max(0, elapsed) : 0, seconds)
  }

  private func handlePeriodicTime(_ seconds: TimeInterval) {
    guard !isTornDown, seconds.isFinite else { return }
    callbacks.onTimeUpdate(max(0, seconds), Self.validDuration(of: item.duration))
  }

  private func handleEnded() {
    guard !isTornDown else { return }
    expectsPlaying = false
    hasStartedPlaying = false
    callbacks.onEnded()
  }

  nonisolated static func validDuration(of time: CMTime) -> TimeInterval? {
    guard time.isValid, !time.isIndefinite else { return nil }
    let seconds = CMTimeGetSeconds(time)
    return seconds.isFinite && seconds > 0 ? seconds : nil
  }
}

// MARK: - Single-active inline audio controller

/// Plain `@MainActor @Observable` playback coordinator for transcript audio cards.
/// Lives outside TCA stores so periodic time updates and scrubber drags never flood reducers.
/// At most one clip plays at a time; starting clip B automatically pauses clip A.
@MainActor @Observable
final class InlineAudioPlayerController {
  fileprivate static let shared = InlineAudioPlayerController()

  /// Sanitized user-facing playback error (never leaks raw `Error.localizedDescription`).
  nonisolated static let errorMessage = "Couldn’t play audio"

  nonisolated struct Key: Hashable, Sendable {
    var serverID: String
    var path: String

    init(serverID: String, path: String) {
      self.serverID = serverID
      self.path = path
    }

    init(file: AgentFileReference, server: OpenCodeServer, directory: String?) {
      self.serverID = server.persistenceID
      self.path = file.target(in: directory)?.absolutePath ?? file.path
    }
  }

  nonisolated enum Phase: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case failed
  }

  nonisolated struct ClipState: Equatable, Sendable {
    var phase: Phase = .idle
    var elapsed: TimeInterval = 0
    var duration: TimeInterval? = nil

    var isPlaying: Bool { phase == .playing }
    var isLoading: Bool { phase == .loading }
    var isActive: Bool { phase == .playing || phase == .paused }
    var isFailed: Bool { phase == .failed }

    var errorMessage: String? {
      phase == .failed ? InlineAudioPlayerController.errorMessage : nil
    }

    var progress: Double {
      guard let duration, duration.isFinite, duration > 0 else { return 0 }
      return InlineAudioPlayerController.clampedFraction(elapsed / duration)
    }
  }

  nonisolated enum TimeDisplay: Equatable, Sendable {
    case resting(String)
    case active(elapsed: String, total: String?)
    case failed(String)
  }

  private nonisolated final class TeardownBox: @unchecked Sendable {
    private let lock = NSLock()
    private var loadTask: Task<Void, Never>?
    private var holder: (AudioSessionOwner.Holder, MediaPlaybackAudio)?
    private var handleCleanup: (@Sendable () -> Void)?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    func setLoadTask(_ task: Task<Void, Never>?) {
      let previous = lock.withLock { () -> Task<Void, Never>? in
        let old = loadTask
        loadTask = task
        return old
      }
      previous?.cancel()
    }

    func setHolder(_ holder: AudioSessionOwner.Holder, audio: MediaPlaybackAudio) {
      let previous = lock.withLock { () -> (AudioSessionOwner.Holder, MediaPlaybackAudio)? in
        let old = self.holder
        self.holder = (holder, audio)
        return old
      }
      if let (oldHolder, oldAudio) = previous {
        oldAudio.perform { oldHolder.release() }
      }
    }

    func takeHolder() -> (AudioSessionOwner.Holder, MediaPlaybackAudio)? {
      lock.withLock {
        let current = holder
        holder = nil
        return current
      }
    }

    func invalidateHolderActivation() {
      let current = lock.withLock { holder?.0 }
      current?.invalidateActivation()
    }

    func setHandleCleanup(_ cleanup: (@Sendable () -> Void)?) {
      lock.withLock { handleCleanup = cleanup }
    }

    func addObserver(_ observer: any NSObjectProtocol, in center: NotificationCenter) {
      lock.withLock { observers.append((center, observer)) }
    }

    func teardownAll() {
      let snapshot = lock.withLock {
        let state = (loadTask, holder, handleCleanup, observers)
        loadTask = nil
        holder = nil
        handleCleanup = nil
        observers = []
        return state
      }
      snapshot.0?.cancel()
      for (center, observer) in snapshot.3 {
        center.removeObserver(observer)
      }
      snapshot.2?()
      if let (holder, audio) = snapshot.1 {
        audio.perform { holder.release() }
      }
    }
  }

  // Observable state — inactive cards avoid reading `activeElapsed`, and
  // `rememberedDurations` writes are guarded on inequality so 20 Hz ticks
  // only re-render the single active audio card.
  private(set) var activeKey: Key?
  private(set) var activePhase: Phase = .idle
  private(set) var activeElapsed: TimeInterval = 0
  private(set) var activeDuration: TimeInterval?
  private var rememberedDurations: [Key: TimeInterval] = [:]
  private var pausedElapsed: [Key: TimeInterval] = [:]
  private var failedKeys: Set<Key> = []

  /// Lazy provider of tool-call fallback paths from the visible transcript (called only on tap).
  @ObservationIgnored var fallbackPathsProvider: (@MainActor () -> [String])?

  @ObservationIgnored private let audioOwner: AudioSessionOwner
  @ObservationIgnored private let audio: MediaPlaybackAudio
  @ObservationIgnored private let haptics: HapticsClient
  @ObservationIgnored private let backend: InlineAudioPlayerBackend
  @ObservationIgnored private let teardownBox = TeardownBox()
  @ObservationIgnored private var activeHandle: (any InlineAudioPlayerHandle)?
  @ObservationIgnored private var activeSourceContext: (file: AgentFileReference, server: OpenCodeServer, directory: String?, fallbackPaths: [String])?
  @ObservationIgnored private var activeDidFallbackFromStreaming = false
  @ObservationIgnored private var activeWantsToPlay = false
  @ObservationIgnored private var activeIsReady = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var activationToken = 0
  @ObservationIgnored private var scrubbingKey: Key?

  init(
    audioOwner: AudioSessionOwner? = nil,
    audio: MediaPlaybackAudio? = nil,
    haptics: HapticsClient? = nil,
    backend: InlineAudioPlayerBackend = .live,
    notifications: NotificationCenter = .default,
    observesInterruptions: Bool = true
  ) {
    @Dependency(\.audioSessionOwner) var defaultOwner
    @Dependency(\.mediaPlaybackAudio) var defaultAudio
    @Dependency(\.haptics) var defaultHaptics
    self.audioOwner = audioOwner ?? defaultOwner
    self.audio = audio ?? defaultAudio
    self.haptics = haptics ?? defaultHaptics
    self.backend = backend

    if observesInterruptions {
      let box = teardownBox
      let interruption = notifications.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil,
        queue: nil
      ) { @Sendable [weak self, box] notification in
        let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        guard raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began else { return }
        box.invalidateHolderActivation()
        Task { @MainActor [weak self] in
          self?.pause()
        }
      }
      teardownBox.addObserver(interruption, in: notifications)

      let routeChange = notifications.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: nil
      ) { @Sendable [weak self] notification in
        let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        guard raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable else { return }
        Task { @MainActor [weak self] in
          self?.pause()
        }
      }
      teardownBox.addObserver(routeChange, in: notifications)

      let background = notifications.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil,
        queue: nil
      ) { @Sendable [weak self] _ in
        Task { @MainActor [weak self] in
          self?.pause()
        }
      }
      teardownBox.addObserver(background, in: notifications)
    }
  }

  // Explicit and nonisolated (swiftlang/swift#88036).
  nonisolated deinit {
    teardownBox.teardownAll()
  }

  /// Current presentation snapshot for one audio card.
  func snapshot(for key: Key, durationFallback: TimeInterval? = nil) -> ClipState {
    if activeKey == key {
      let duration = activeDuration ?? rememberedDurations[key] ?? Self.validDuration(durationFallback)
      return ClipState(phase: activePhase, elapsed: activeElapsed, duration: duration)
    }
    let duration = rememberedDurations[key] ?? Self.validDuration(durationFallback)
    if let paused = pausedElapsed[key], paused > 0 {
      return ClipState(phase: .paused, elapsed: paused, duration: duration)
    }
    if failedKeys.contains(key) {
      return ClipState(phase: .failed, elapsed: 0, duration: duration)
    }
    return ClipState(phase: .idle, elapsed: 0, duration: duration)
  }

  /// Stores a known finite positive duration for a clip (memory only).
  func rememberDuration(_ duration: TimeInterval, for key: Key) {
    guard let valid = Self.validDuration(duration) else { return }
    if rememberedDurations[key] != valid {
      rememberedDurations[key] = valid
    }
    if activeKey == key, activeDuration != valid {
      activeDuration = valid
    }
  }

  /// Plays, pauses, resumes, or retries `file`. Starting a different clip pauses any active one.
  func togglePlayPause(file: AgentFileReference, server: OpenCodeServer, directory: String?) {
    haptics.play(.tap)
    let key = Key(file: file, server: server, directory: directory)
    if activeKey == key {
      switch activePhase {
      case .playing:
        pause()
      case .loading:
        stopActive(savePausedPosition: true)
      case .paused:
        if let handle = activeHandle {
          if failedKeys.contains(key) { failedKeys.remove(key) }
          activeWantsToPlay = true
          activePhase = activeIsReady ? .playing : .loading
          activateAudioAndPlay(generation: generation, handle: handle)
        } else {
          startLoading(
            key: key,
            file: file,
            server: server,
            directory: directory,
            fallbackPaths: resolvedFallbackPaths(for: file),
            allowStreaming: true,
            didFallback: false,
            resumeAt: pausedElapsed[key] ?? activeElapsed
          )
        }
      case .idle, .failed:
        startLoading(
          key: key,
          file: file,
          server: server,
          directory: directory,
          fallbackPaths: resolvedFallbackPaths(for: file),
          allowStreaming: true,
          didFallback: false,
          resumeAt: 0
        )
      }
      return
    }

    stopActive(savePausedPosition: true)
    startLoading(
      key: key,
      file: file,
      server: server,
      directory: directory,
      fallbackPaths: resolvedFallbackPaths(for: file),
      allowStreaming: true,
      didFallback: false,
      resumeAt: pausedElapsed[key] ?? 0
    )
  }

  /// Pauses whichever clip is currently active (fullscreen open, session switch,
  /// backgrounding, interruption, route disconnect, or a starting call/dictation).
  func pause() {
    guard let key = activeKey else { return }
    switch activePhase {
    case .loading:
      stopActive(savePausedPosition: true)
    case .playing:
      activationToken &+= 1
      activeWantsToPlay = false
      activeHandle?.pause()
      activePhase = .paused
      if activeElapsed > 0, pausedElapsed[key] != activeElapsed {
        pausedElapsed[key] = activeElapsed
      }
      releaseAudioHolder()
    case .paused, .idle, .failed:
      break
    }
  }

  func beginScrub(for key: Key) {
    scrubbingKey = key
  }

  func cancelScrub(for key: Key) {
    if scrubbingKey == key {
      scrubbingKey = nil
    }
  }

  /// Seeks `key` to `fraction` (clamped to `0...1`). Inactive clips save the position for resume.
  func seek(toFraction fraction: Double, for key: Key, durationHint: TimeInterval? = nil) {
    if scrubbingKey == key {
      scrubbingKey = nil
    }
    let duration = (activeKey == key ? activeDuration : nil)
      ?? rememberedDurations[key]
      ?? Self.validDuration(durationHint)
    guard let duration, duration.isFinite, duration > 0 else { return }
    let target = Self.targetTime(forFraction: fraction, duration: duration)
    if rememberedDurations[key] != duration {
      rememberedDurations[key] = duration
    }
    if activeKey == key {
      activeElapsed = target
      if activePhase == .paused {
        if target > 0 { pausedElapsed[key] = target } else { pausedElapsed.removeValue(forKey: key) }
      }
      activeHandle?.seek(to: target)
    } else if target > 0 {
      pausedElapsed[key] = target
    } else {
      pausedElapsed.removeValue(forKey: key)
    }
  }

  /// VoiceOver adjustable scrubber action: steps backward or forward proportionally.
  func stepAccessibility(
    direction: AccessibilityAdjustmentDirection,
    for key: Key,
    durationHint: TimeInterval? = nil
  ) {
    let current = snapshot(for: key, durationFallback: durationHint)
    guard let duration = current.duration, duration.isFinite, duration > 0 else { return }
    let step = Self.accessibilityStep(for: duration)
    let nextSeconds: TimeInterval
    switch direction {
    case .increment:
      nextSeconds = current.elapsed + step
    case .decrement:
      nextSeconds = current.elapsed - step
    @unknown default:
      return
    }
    seek(toFraction: nextSeconds / duration, for: key, durationHint: duration)
  }

  // MARK: - Internal lifecycle

  private func resolvedFallbackPaths(for file: AgentFileReference) -> [String] {
    guard file.isRelativeForFallback else { return [] }
    return fallbackPathsProvider?() ?? []
  }

  private func startLoading(
    key: Key,
    file: AgentFileReference,
    server: OpenCodeServer,
    directory: String?,
    fallbackPaths: [String],
    allowStreaming: Bool,
    didFallback: Bool,
    resumeAt: TimeInterval
  ) {
    generation &+= 1
    activationToken &+= 1
    let currentGeneration = generation
    if failedKeys.contains(key) { failedKeys.remove(key) }
    activeKey = key
    activePhase = .loading
    activeElapsed = resumeAt.isFinite ? max(0, resumeAt) : 0
    activeDuration = rememberedDurations[key]
      ?? Self.validDuration(SessionMediaTileLoader.cached(file, server: server, directory: directory)?.duration)
    activeSourceContext = (file, server, directory, fallbackPaths)
    activeDidFallbackFromStreaming = didFallback
    activeWantsToPlay = true
    activeIsReady = false

    let backend = self.backend
    let task = Task { [weak self] in
      do {
        let source = try await backend.resolve(file, server, directory, fallbackPaths, allowStreaming)
        try Task.checkCancellation()
        self?.attachResolvedSource(source, key: key, generation: currentGeneration, resumeAt: resumeAt)
      } catch is CancellationError {
        return
      } catch {
        if Task.isCancelled { return }
        AppLog.network.error("Inline audio load failed: \(OpenCodeClient.logDescription(error))")
        guard let self, self.generation == currentGeneration, self.activeKey == key else { return }
        self.failActive()
      }
    }
    teardownBox.setLoadTask(task)
  }

  private func attachResolvedSource(
    _ source: InlineAudioSource,
    key: Key,
    generation currentGeneration: Int,
    resumeAt: TimeInterval
  ) {
    guard generation == currentGeneration, activeKey == key, activeWantsToPlay else { return }
    let callbacks = InlineAudioPlayerCallbacks(
      onReady: { [weak self] duration in
        self?.handleReady(duration, key: key, generation: currentGeneration)
      },
      onTimeUpdate: { [weak self] elapsed, duration in
        self?.handleTimeUpdate(elapsed: elapsed, duration: duration, key: key, generation: currentGeneration)
      },
      onExternalPause: { [weak self] in
        self?.handleExternalPause(key: key, generation: currentGeneration)
      },
      onEnded: { [weak self] in
        self?.handleEnded(key: key, generation: currentGeneration)
      },
      onFailed: { [weak self] error in
        self?.handleFailure(error, key: key, generation: currentGeneration)
      }
    )
    do {
      let handle = try backend.makePlayer(source, audio, callbacks)
      activeHandle = handle
      teardownBox.setHandleCleanup(handle.nonisolatedTeardown)
      if resumeAt.isFinite, resumeAt > 0 {
        handle.seek(to: resumeAt)
      }
      activateAudioAndPlay(generation: currentGeneration, handle: handle)
    } catch {
      AppLog.network.error("Inline audio player init failed: \(OpenCodeClient.logDescription(error))")
      failActive()
    }
  }

  private func activateAudioAndPlay(generation currentGeneration: Int, handle: any InlineAudioPlayerHandle) {
    releaseAudioHolder()
    activationToken &+= 1
    let token = activationToken
    let owner = audioOwner
    let audio = self.audio
    let holder = owner.holder(
      deactivate: audio.deactivate,
      onSuperseded: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, self.activationToken == token else { return }
          self.pause()
        }
      }
    )
    teardownBox.setHolder(holder, audio: audio)
    audio.perform { [weak self, holder, owner, audio] in
      var activated = false
      do {
        try holder.activate {
          // Joins an already-active call's or dictation's `.playAndRecord` session
          // rather than switching category out from under their microphone.
          try audio.activate(owner.activeCount > 1)
        }
        activated = true
      } catch {
        holder.release()
      }
      let didActivate = activated
      Task { @MainActor [weak self] in
        guard let self,
              self.generation == currentGeneration,
              self.activationToken == token,
              self.activeHandle === handle else {
          if didActivate {
            audio.perform { holder.release() }
          }
          return
        }
        guard didActivate else {
          self.failActive()
          return
        }
        guard self.activeWantsToPlay else {
          self.releaseAudioHolder()
          return
        }
        handle.play()
      }
    }
  }

  private func handleReady(_ duration: TimeInterval?, key: Key, generation currentGeneration: Int) {
    guard generation == currentGeneration, activeKey == key else { return }
    if let valid = Self.validDuration(duration) {
      if activeDuration != valid { activeDuration = valid }
      if rememberedDurations[key] != valid { rememberedDurations[key] = valid }
    }
    activeIsReady = true
    if activeWantsToPlay {
      activePhase = .playing
    }
  }

  private func handleTimeUpdate(
    elapsed: TimeInterval,
    duration: TimeInterval?,
    key: Key,
    generation currentGeneration: Int
  ) {
    guard generation == currentGeneration, activeKey == key else { return }
    if let valid = Self.validDuration(duration) {
      if activeDuration != valid { activeDuration = valid }
      if rememberedDurations[key] != valid { rememberedDurations[key] = valid }
    }
    guard scrubbingKey != key, elapsed.isFinite else { return }
    let upperBound = activeDuration ?? rememberedDurations[key]
    let clamped = max(0, upperBound.map { min(elapsed, $0) } ?? elapsed)
    if abs(activeElapsed - clamped) >= 0.01 || (clamped == 0 && activeElapsed != 0) {
      activeElapsed = clamped
    }
  }

  private func handleExternalPause(key: Key, generation currentGeneration: Int) {
    guard generation == currentGeneration, activeKey == key, activePhase == .playing else { return }
    pause()
  }

  private func handleEnded(key: Key, generation currentGeneration: Int) {
    guard generation == currentGeneration, activeKey == key else { return }
    generation &+= 1
    activationToken &+= 1
    teardownBox.setLoadTask(nil)
    teardownActiveHandle()
    releaseAudioHolder()
    pausedElapsed.removeValue(forKey: key)
    activeWantsToPlay = false
    activeIsReady = false
    activeKey = nil
    activePhase = .idle
    activeElapsed = 0
    activeDuration = nil
    activeSourceContext = nil
    activeDidFallbackFromStreaming = false
  }

  private func handleFailure(_ error: AgentFileError?, key: Key, generation currentGeneration: Int) {
    guard generation == currentGeneration, activeKey == key else { return }
    if activeHandle?.isStreaming == true,
       !activeDidFallbackFromStreaming,
       Self.canFallbackFromStreaming(error),
       let context = activeSourceContext {
      let resumeAt = activeElapsed
      teardownBox.setLoadTask(nil)
      teardownActiveHandle()
      releaseAudioHolder()
      startLoading(
        key: key,
        file: context.file,
        server: context.server,
        directory: context.directory,
        fallbackPaths: context.fallbackPaths,
        allowStreaming: false,
        didFallback: true,
        resumeAt: resumeAt
      )
      return
    }
    failActive()
  }

  private func failActive() {
    generation &+= 1
    activationToken &+= 1
    teardownBox.setLoadTask(nil)
    teardownActiveHandle()
    releaseAudioHolder()
    activeWantsToPlay = false
    activeIsReady = false
    if let key = activeKey {
      failedKeys.insert(key)
      pausedElapsed.removeValue(forKey: key)
    }
    activePhase = .failed
    activeElapsed = 0
  }

  private func stopActive(savePausedPosition: Bool) {
    if let previousKey = activeKey {
      if savePausedPosition, (activePhase == .playing || activePhase == .paused), activeElapsed > 0 {
        pausedElapsed[previousKey] = activeElapsed
      }
      if activePhase == .playing {
        activeHandle?.pause()
      }
    }
    generation &+= 1
    activationToken &+= 1
    teardownBox.setLoadTask(nil)
    teardownActiveHandle()
    releaseAudioHolder()
    activeWantsToPlay = false
    activeIsReady = false
    activeKey = nil
    activePhase = .idle
    activeElapsed = 0
    activeDuration = nil
    activeSourceContext = nil
    activeDidFallbackFromStreaming = false
    scrubbingKey = nil
  }

  private func teardownActiveHandle() {
    teardownBox.setHandleCleanup(nil)
    activeHandle?.teardown()
    activeHandle = nil
  }

  private func releaseAudioHolder() {
    guard let (holder, audio) = teardownBox.takeHolder() else { return }
    audio.perform {
      holder.release()
    }
  }

  // MARK: - Formatting, error sanitization, and scrubber math

  /// Always returns `"Couldn’t play audio"`, ensuring raw OS/network errors never reach the UI.
  nonisolated static func sanitizedErrorMessage(for _: (any Error)? = nil) -> String {
    errorMessage
  }

  /// Uppercase extension label (`"WAV"`, `"M4A"`, `"MP3"`), falling back to `"AUDIO"`.
  nonisolated static func formatLabel(for fileName: String) -> String {
    let ext = AttachmentFileType.fileExtension(fileName).uppercased()
    return ext.isEmpty ? "AUDIO" : ext
  }

  /// Time/status label for the card's top-right slot:
  /// - At rest / loading: `"WAV"` (or `"WAV · 0:16"` when duration is known)
  /// - Playing / paused / scrubbing: `"0:05"` + `" / 0:16"` (elapsed primary, `/ duration` secondary)
  /// - Failed: `"Couldn’t play audio"`
  nonisolated static func timeDisplay(
    fileName: String,
    state: ClipState,
    scrubFraction: Double? = nil
  ) -> TimeDisplay {
    if let scrubFraction, let duration = validDuration(state.duration) {
      let target = targetTime(forFraction: scrubFraction, duration: duration)
      return .active(elapsed: ClockText.duration(target), total: ClockText.duration(duration))
    }
    switch state.phase {
    case .idle, .loading:
      let format = formatLabel(for: fileName)
      if let duration = validDuration(state.duration) {
        return .resting("\(format) · \(ClockText.duration(duration))")
      }
      return .resting(format)
    case .playing, .paused:
      let safeElapsed = state.elapsed.isFinite ? max(0, state.elapsed) : 0
      if let duration = validDuration(state.duration) {
        return .active(
          elapsed: ClockText.duration(min(safeElapsed, duration)),
          total: ClockText.duration(duration)
        )
      }
      return .active(elapsed: ClockText.duration(safeElapsed), total: nil)
    case .failed:
      return .failed(errorMessage)
    }
  }

  /// Clamps a scrubber fraction into `0...1`, mapping NaN and infinities safely to `0`.
  nonisolated static func clampedFraction(_ value: Double) -> Double {
    guard value.isFinite else { return 0 }
    return min(max(value, 0), 1)
  }

  /// Converts a normalized scrubber fraction to seconds within `0...duration`.
  nonisolated static func targetTime(forFraction fraction: Double, duration: TimeInterval) -> TimeInterval {
    guard let valid = validDuration(duration) else { return 0 }
    return clampedFraction(fraction) * valid
  }

  /// VoiceOver increment/decrement step (10% of duration, bounded to `1...15` s).
  nonisolated static func accessibilityStep(for duration: TimeInterval) -> TimeInterval {
    guard let valid = validDuration(duration) else { return 5 }
    return min(15, max(1, (valid * 0.1).rounded()))
  }

  /// Non-404, non-auth streaming errors fall back once to a full download.
  nonisolated static func canFallbackFromStreaming(_ error: AgentFileError?) -> Bool {
    guard let error else { return true }
    return error != .notFound && error != .unauthorized
  }

  private nonisolated static func validDuration(_ seconds: TimeInterval?) -> TimeInterval? {
    guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
    return seconds
  }
}

// MARK: - Dependency registration & environment

nonisolated struct InlineAudioPlayerClient: Sendable {
  var controller: @MainActor @Sendable () -> InlineAudioPlayerController
  var pause: @MainActor @Sendable () -> Void = {}
}

nonisolated extension InlineAudioPlayerClient: DependencyKey {
  static let liveValue = Self(
    controller: { InlineAudioPlayerController.shared },
    pause: { InlineAudioPlayerController.shared.pause() }
  )
  static let testValue = Self(
    controller: { InlineAudioPlayerController(observesInterruptions: false) },
    pause: {}
  )
}

nonisolated extension DependencyValues {
  var inlineAudioPlayer: InlineAudioPlayerClient {
    get { self[InlineAudioPlayerClient.self] }
    set { self[InlineAudioPlayerClient.self] = newValue }
  }
}

extension EnvironmentValues {
  /// Shared single-active inline audio controller for transcript audio cards.
  @Entry var inlineAudioPlayer: InlineAudioPlayerController? = nil
}