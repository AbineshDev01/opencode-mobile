import AVFAudio
import Foundation
import Observation
import Synchronization

// Compiled into both OpenCode and OpenCodeShare (no TCA, Dependencies or Sharing).
// Holds the shared App Group switch, PCM conversion, pre-model audio buffering, transcript joining, and the observable dictation controller.

nonisolated enum ShareDictationSettings {
  static let key = "experimental-share-sheet-dictation"

  static var groupDefaults: UserDefaults? {
    AppGroup.containerURL != nil ? UserDefaults(suiteName: AppGroup.identifier) : nil
  }

  static func isEnabled(in defaults: UserDefaults? = groupDefaults) -> Bool {
#if APP_STORE
    return false
#else
    return defaults?.bool(forKey: key) ?? false
#endif
  }

  static func sync(_ enabled: Bool, to defaults: UserDefaults? = groupDefaults) {
#if APP_STORE
    defaults?.removeObject(forKey: key)
#else
    guard let defaults else { return }
    if defaults.object(forKey: key) as? Bool != enabled {
      defaults.set(enabled, forKey: key)
    }
#endif
  }

#if DEBUG
  static let labScriptKey = "lab-share-dictation-script"

  static func syncLabScriptFromEnvironment(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    to defaults: UserDefaults? = groupDefaults
  ) {
    guard let defaults else { return }
    let text: String? = if let explicit = environment["OPENCODE_LAB_DICTATION_TEXT"], !explicit.isEmpty {
      explicit
    } else if environment["OPENCODE_LAB_DICTATION"] == "1" {
      "Can you check why this layout clips on compact widths?"
    } else {
      nil
    }
    if let text {
      if defaults.string(forKey: labScriptKey) != text {
        defaults.set(text, forKey: labScriptKey)
      }
    } else if defaults.object(forKey: labScriptKey) != nil {
      defaults.removeObject(forKey: labScriptKey)
    }
  }

  static func labScript(in defaults: UserDefaults? = groupDefaults) -> String? {
    guard let text = defaults?.string(forKey: labScriptKey), !text.isEmpty else { return nil }
    return text
  }
#endif
}

nonisolated enum ShareDictationError: Error, LocalizedError, Equatable, Sendable {
  case microphoneDenied
  case lowMemory
  case localeUnsupported
  case audioUnavailable

  var errorDescription: String? {
    switch self {
    case .microphoneDenied: "Couldn’t start dictation: allow Microphone in Settings"
    case .lowMemory: "Couldn’t start dictation: not enough memory here"
    case .localeUnsupported: "Couldn’t dictate in this language yet"
    case .audioUnavailable: "Couldn’t start dictation right now"
    }
  }
}

nonisolated enum ShareDictationPCM {
  /// Wraps little-endian signed 16-bit mono PCM bytes (including unaligned `Data` slices)
  /// into a freshly allocated `AVAudioPCMBuffer`.
  static func makeInt16Buffer(from data: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
    let frames = data.count / MemoryLayout<Int16>.size
    guard frames > 0, sampleRate > 0, sampleRate.isFinite,
          let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: sampleRate,
            channels: 1,
            interleaved: true
          ),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
    else { return nil }
    buffer.frameLength = AVAudioFrameCount(frames)
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress, let destination = buffer.int16ChannelData?[0] else { return }
      memcpy(destination, base, frames * MemoryLayout<Int16>.size)
    }
    return buffer
  }

  /// Copies an `AVAudioPCMBuffer` whose backing memory belongs to a render tap.
  static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard buffer.frameLength > 0,
          let copied = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
    else { return nil }
    copied.frameLength = buffer.frameLength
    let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
    let destination = UnsafeMutableAudioBufferListPointer(copied.mutableAudioBufferList)
    for (from, to) in zip(source, destination) {
      guard let fromData = from.mData, let toData = to.mData else { return nil }
      memcpy(toData, fromData, Int(min(from.mDataByteSize, to.mDataByteSize)))
    }
    return copied
  }
}

/// Converts arbitrary input `AVAudioPCMBuffer`s (hardware Float32 or WebKit Int16)
/// to the mono 16-bit signed integer format `SpeechAnalyzer` expects.
nonisolated final class ShareAudioBufferConverter: @unchecked Sendable {
  let targetFormat: AVAudioFormat
  private let expectedSourceFormat: AVAudioFormat?
  private var cachedSourceFormat: AVAudioFormat?
  private var converter: AVAudioConverter?

  init?(from expectedSourceFormat: AVAudioFormat? = nil, targetFormat: AVAudioFormat) {
    if let expectedSourceFormat {
      guard expectedSourceFormat.channelCount > 0,
            expectedSourceFormat.sampleRate > 0,
            expectedSourceFormat.sampleRate.isFinite
      else { return nil }
    }
    let validRate = targetFormat.sampleRate > 0 && targetFormat.sampleRate.isFinite
    let normalized: AVAudioFormat? = if targetFormat.commonFormat == .pcmFormatInt16,
                                        targetFormat.channelCount == 1,
                                        validRate {
      targetFormat
    } else {
      AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: validRate ? targetFormat.sampleRate : 16_000,
        channels: 1,
        interleaved: true
      )
    }
    guard let normalized else { return nil }
    self.targetFormat = normalized
    self.expectedSourceFormat = expectedSourceFormat
    if let expectedSourceFormat, expectedSourceFormat != normalized {
      guard let created = AVAudioConverter(from: expectedSourceFormat, to: normalized) else { return nil }
      created.primeMethod = .none
      cachedSourceFormat = expectedSourceFormat
      converter = created
    }
  }

  /// Converts `buffer` to `targetFormat`. When `ownsMemory` is false (an `AVAudioEngine`
  /// render tap), matching-format buffers are copied so reusable tap memory never aliases.
  func convert(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = false) -> AVAudioPCMBuffer? {
    let source = buffer.format
    if let expectedSourceFormat, source != expectedSourceFormat { return nil }
    guard buffer.frameLength > 0,
          source.channelCount > 0,
          source.sampleRate > 0,
          source.sampleRate.isFinite
    else { return nil }
    if source == targetFormat {
      return ownsMemory ? buffer : ShareDictationPCM.copy(buffer)
    }
    if cachedSourceFormat != source {
      cachedSourceFormat = source
      converter = AVAudioConverter(from: source, to: targetFormat)
      converter?.primeMethod = .none
    }
    guard let converter else { return nil }
    let ratio = targetFormat.sampleRate / source.sampleRate
    let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
    guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }
    var supplied = false
    var error: NSError?
    converter.convert(to: converted, error: &error) { _, status in
      if supplied {
        status.pointee = .noDataNow
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, converted.frameLength > 0 else { return nil }
    return converted
  }
}

/// Accumulates `SpeechTranscriber` / `DictationTranscriber` segments into one live string:
/// finalized segments settle in order; volatile segments replace the tentative tail.
nonisolated struct ShareTranscriptAccumulator: Equatable, Sendable {
  private static let closingPunctuation: Set<Character> = [
    ".", ",", "!", "?", ":", ";", ")", "]", "}", "”", "’", "…", "%", "‰", "°",
    "。", "，", "！", "？", "：", "；", "、", "）", "】", "」", "』",
  ]

  private(set) var settled = ""
  private(set) var tentative = ""

  var text: String {
    Self.join(settled, tentative)
  }

  @discardableResult
  mutating func apply(_ segment: String, isFinal: Bool) -> String {
    let cleaned = Self.cleanSegment(segment)
    if isFinal {
      if !cleaned.isEmpty {
        settled = Self.join(settled, cleaned)
      }
      tentative = ""
    } else {
      tentative = cleaned
    }
    return text
  }

  /// Trims horizontal spaces at segment edges while preserving dictated newlines (`\n`).
  private static func cleanSegment(_ raw: String) -> String {
    var start = raw.startIndex
    var end = raw.endIndex
    while start < end, raw[start] == " " || raw[start] == "\t" {
      start = raw.index(after: start)
    }
    while end > start {
      let previous = raw.index(before: end)
      guard raw[previous] == " " || raw[previous] == "\t" else { break }
      end = previous
    }
    return String(raw[start..<end])
  }

  static func join(_ first: String, _ second: String) -> String {
    if first.isEmpty { return second }
    if second.isEmpty { return first }
    guard let last = first.last, let next = second.first else { return first + second }
    if last.isWhitespace || next.isWhitespace || joinsWithoutSpace(last, next) {
      return first + second
    }
    return first + " " + second
  }

  static func joinsWithoutSpace(_ last: Character, _ first: Character) -> Bool {
    if closingPunctuation.contains(first) { return true }
    if last == "(" || last == "[" || last == "{" || last == "“" || last == "/" { return true }
    guard let a = last.unicodeScalars.first?.value, let b = first.unicodeScalars.first?.value else {
      return false
    }
    func isCJK(_ scalar: UInt32) -> Bool {
      (0x3041...0x30FF).contains(scalar)
        || (0x3400...0x4DBF).contains(scalar)
        || (0x4E00...0x9FFF).contains(scalar)
        || (0xF900...0xFAFF).contains(scalar)
        || (0x3000...0x303F).contains(scalar)
    }
    return isCJK(a) || isCJK(b)
  }
}

nonisolated enum ShareDictationText {
  /// The draft with the dictated words after it: one space between words,
  /// none before closing punctuation or between CJK characters.
  static func combined(draft: String, transcript: String) -> String {
    let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return draft }
    return ShareTranscriptAccumulator.join(draft, trimmed)
  }
}

/// Audio captured before `SpeechAnalyzer` is ready (the model warming up or
/// downloading), held in its source format and replayed in order once it
/// connects, so the first word spoken on touch-down is never lost. Bounded
/// by bytes: past `capacity` the newest buffers are dropped, keeping the
/// start of what was said.
nonisolated struct SharePendingAudio: @unchecked Sendable {
  /// About 32 s of 48 kHz mono Float32 (the usual hardware tap).
  static let defaultCapacity = 6 * 1_048_576

  let capacity: Int
  private(set) var buffers: [AVAudioPCMBuffer] = []
  private(set) var bytes = 0

  init(capacity: Int = SharePendingAudio.defaultCapacity) {
    self.capacity = capacity
  }

  static func byteCount(of buffer: AVAudioPCMBuffer) -> Int {
    Int(buffer.frameLength) * Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
      * (buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount))
  }

  /// Keeps `buffer` if it fits, copied unless this owns its memory (a
  /// render tap reuses its own).
  @discardableResult
  mutating func append(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = true) -> Bool {
    let size = Self.byteCount(of: buffer)
    guard buffer.frameLength > 0, bytes + size <= capacity,
          let kept = ownsMemory ? buffer : ShareDictationPCM.copy(buffer) else { return false }
    buffers.append(kept)
    bytes += size
    return true
  }

  /// Hands back everything held, oldest first, and empties.
  mutating func drain() -> [AVAudioPCMBuffer] {
    defer { removeAll() }
    return buffers
  }

  mutating func removeAll() {
    buffers = []
    bytes = 0
  }
}

/// Thread-safe bridge from an audio render tap (or WebKit PCM callback) to a speech
/// analyzer: holds pre-warmup buffers in `SharePendingAudio` until `connect`, then
/// converts and delivers mono Int16 buffers in order.
nonisolated final class ShareAudioStreamBuffer: Sendable {
  private struct State: @unchecked Sendable {
    var pending: SharePendingAudio
    var converter: ShareAudioBufferConverter?
    var deliver: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var finish: (@Sendable () -> Void)?
    var ended = false
    var discarded = false
  }

  private let state: Mutex<State>

  init(capacity: Int = SharePendingAudio.defaultCapacity) {
    state = Mutex(State(pending: SharePendingAudio(capacity: capacity)))
  }

  func append(_ buffer: AVAudioPCMBuffer, ownsMemory: Bool = false) {
    state.withLock { state in
      guard !state.ended, !state.discarded else { return }
      if let converter = state.converter, let deliver = state.deliver {
        if let converted = converter.convert(buffer, ownsMemory: ownsMemory) {
          deliver(converted)
        }
      } else {
        // Held until SpeechAnalyzer is ready, so the first word is never lost.
        state.pending.append(buffer, ownsMemory: ownsMemory)
      }
    }
  }

  @discardableResult
  func connect(
    converter: ShareAudioBufferConverter?,
    deliver: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
    finish: @escaping @Sendable () -> Void
  ) -> Bool {
    state.withLock { state in
      guard !state.discarded, let converter else {
        state.pending.removeAll()
        finish()
        return false
      }
      for buffered in state.pending.drain() {
        if let converted = converter.convert(buffered, ownsMemory: true) {
          deliver(converted)
        }
      }
      state.converter = converter
      state.deliver = deliver
      state.finish = finish
      if state.ended { finish() }
      return true
    }
  }

  func end() {
    state.withLock { state in
      state.ended = true
      state.finish?()
    }
  }

  func discard() {
    state.withLock { state in
      state.pending.removeAll()
      state.discarded = true
      state.ended = true
      state.finish?()
    }
  }

  var isDiscarded: Bool { state.withLock { $0.discarded } }
}

nonisolated enum ShareDictationEvent: Equatable, Sendable {
  case ready
  case transcript(String)
  case level(Float)
}

@MainActor
struct ShareDictationClient {
  var start: (_ id: Int, _ levels: DictationLevels) -> AsyncThrowingStream<ShareDictationEvent, Error>
  var stop: (_ id: Int) async -> Void
  /// Cancels synchronously on `@MainActor` so sheet dismissal tears down WebKit
  /// and audio capture before `ShareViewController` deallocates.
  var cancel: (_ id: Int) -> Void

  static let noop = Self(
    start: { _, _ in AsyncThrowingStream { $0.finish() } },
    stop: { _ in },
    cancel: { _ in }
  )
}

/// Share Sheet dictation, as the composer's (`SessionFeature+Dictation`):
/// the mic records from touch-down; a hold sends on release, slides up to
/// lock or left to cancel; a tap locks hands-free. The words stay here,
/// never in the draft, until Stop or Send lands them after what was typed;
/// Cancel leaves the draft exactly as it was.
@MainActor @Observable
final class ShareDictationController {
  nonisolated deinit {}  // swiftlang/swift#88036; see ConnectionMonitor

  enum Phase: Equatable, Sendable {
    case idle
    /// The mic is on but the speech model is still setting up.
    case starting
    case recording
    case finishing(send: Bool)

    var isFinishing: Bool {
      if case .finishing = self { true } else { false }
    }

    var isFinishingToDraft: Bool { self == .finishing(send: false) }
    var isFinishingToSend: Bool { self == .finishing(send: true) }
  }

  /// The press behind the recording: held, or locked hands-free.
  struct Hold: Equatable, Sendable {
    var isLocked = false
    /// What sliding has armed while held. Locked by sliding keeps `.lock`;
    /// a tap leaves it nil.
    var armed: DictationArm?
  }

  /// One haptic, played by `ShareView` (`.sensoryFeedback`, the extension's
  /// exception): the app's vocabulary for these moments (`Haptic`).
  struct Feedback: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
      /// `.tap`: the press began, Stop, Send.
      case tap
      /// `.selection`: locked, or a slide disarmed.
      case selection
      /// `.threshold`: a slide armed lock or cancel.
      case threshold
      /// `.cancel`: the recording discarded.
      case cancel
      case error
    }

    var count = 0
    var kind = Kind.tap
  }

  let isEnabled: Bool
  /// What the scope and the hold circle follow (`\.dictationLevels`).
  @ObservationIgnored let levels = DictationLevels()
  @ObservationIgnored private let client: ShareDictationClient
  @ObservationIgnored private var readDraft: () -> String
  @ObservationIgnored private var writeDraft: (String) -> Void
  @ObservationIgnored private var onSendReady: () -> Void
  @ObservationIgnored private var streamTask: Task<Void, Never>?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var activeID: Int?
  /// The words heard so far: never in the draft until the recording ends.
  @ObservationIgnored private var transcript = ""
  /// The app the sheet is over is in front. Away from it, letting go never
  /// sends and a send waiting on its last words leaves them in the draft,
  /// as the composer does when the app leaves (`DictationFeature.State.enterBackground`).
  var isHostActive = true {
    didSet {
      if !isHostActive, phase.isFinishingToSend { phase = .finishing(send: false) }
    }
  }

  private(set) var phase: Phase = .idle
  /// Set from the press until the recording ends: the bar shows while it is.
  private(set) var hold: Hold?
  private(set) var errorMessage: String?
  private(set) var feedback = Feedback()

  init(
    isEnabled: Bool,
    client: ShareDictationClient = .noop,
    readDraft: @escaping () -> String = { "" },
    writeDraft: @escaping (String) -> Void = { _ in },
    onSendReady: @escaping () -> Void = {}
  ) {
    self.isEnabled = isEnabled
    self.client = client
    self.readDraft = readDraft
    self.writeDraft = writeDraft
    self.onSendReady = onSendReady
  }

  func bind(
    readDraft: @escaping () -> String,
    writeDraft: @escaping (String) -> Void,
    onSendReady: @escaping () -> Void
  ) {
    self.readDraft = readDraft
    self.writeDraft = writeDraft
    self.onSendReady = onSendReady
  }

  var isActive: Bool { phase != .idle }
  /// Recording, or still setting up to.
  var isDictating: Bool { phase == .starting || phase == .recording }
  var isFinishingToSend: Bool { phase.isFinishingToSend }

  // MARK: The mic's press (`MicPressGesture`)

  /// The finger landed on the mic: recording starts at once, held.
  func pressBegan() {
    guard isEnabled, !isActive else { return }
    play(.tap)
    start()
    hold = Hold()
  }

  /// Sliding armed lock or cancel, or left both.
  func pressArmed(_ arm: DictationArm?) {
    guard let current = hold, !current.isLocked, current.armed != arm, isDictating else { return }
    hold?.armed = arm
    // The same for lock and cancel: a tap arming, a tick disarming.
    play(arm == nil ? .selection : .threshold)
  }

  /// Let go: commits what's armed; with nothing armed, finishes and sends.
  func pressReleased() {
    guard let current = hold, !current.isLocked else { return }
    guard isHostActive else {
      // The host app is leaving (or Control Center came down) and the touch
      // ended: that's not letting go to send. Recording carries on hands-free.
      hold?.isLocked = true
      hold?.armed = nil
      return
    }
    switch current.armed {
    case .lock:
      // Stays armed: the bar knows it was slid open, not tapped.
      hold?.isLocked = true
      play(.selection)
      return
    case .cancel:
      cancel()
      return
    case nil:
      break
    }
    if phase == .starting {
      // Let go before the mic was ready (the permission prompt took the
      // touch, or setup was slow): recording goes on hands-free.
      hold?.isLocked = true
      return
    }
    guard phase == .recording else { return }
    play(.tap)
    finish(send: true)
  }

  /// A quick tap (`isTapped`), or the system taking the touch: never a
  /// choice to stop or send, so recording carries on hands-free.
  func pressLocked(isTapped: Bool = true) {
    guard let current = hold, !current.isLocked, isDictating else { return }
    hold?.isLocked = true
    hold?.armed = nil
    if isTapped { play(.selection) }
  }

  // MARK: The bar

  /// Stop (■): finalizes the words into the draft for review or editing.
  func stop() {
    guard isDictating else { return }
    play(.tap)
    finish(send: false)
  }

  /// Send (↑): finalizes the words into the draft, then sends (from in
  /// front of the host app only; behind it the words wait in the draft).
  func send() {
    if phase.isFinishingToDraft {
      // Send after Stop, while the last words are still landing.
      play(.tap)
      phase = .finishing(send: isHostActive)
      return
    }
    guard isDictating else { return }
    play(.tap)
    finish(send: isHostActive)
  }

  /// Cancel (×, or slid left and let go): the words go, the draft was never touched.
  func cancel() {
    guard isActive else { return }
    play(.cancel)
    discard()
  }

  /// The sheet closing: stops at once, silently, keeping nothing.
  func teardown() {
    discard()
  }

  func clearError() {
    if errorMessage != nil { errorMessage = nil }
  }

  // MARK: Recording

  private func start() {
    errorMessage = nil
    transcript = ""
    levels.set(0)
    generation &+= 1
    let id = generation
    activeID = id
    phase = .starting

    let stream = client.start(id, levels)
    streamTask = Task { [weak self] in
      guard let self else { return }
      do {
        for try await event in stream {
          guard self.activeID == id else { return }
          self.apply(event)
        }
        guard self.activeID == id else { return }
        self.land(send: self.phase.isFinishingToSend)
      } catch {
        guard self.activeID == id else { return }
        // Words heard before a failure still land, for editing; never sent.
        self.land(send: false)
        if !(error is CancellationError) {
          self.errorMessage = Self.userMessage(for: error)
          self.play(.error)
        }
      }
    }
  }

  private func finish(send: Bool) {
    guard let id = activeID else { return }
    phase = .finishing(send: send)
    let client = client
    Task { await client.stop(id) }
  }

  private func apply(_ event: ShareDictationEvent) {
    switch event {
    case .ready:
      if phase == .starting { phase = .recording }
    case let .transcript(words):
      if phase == .starting { phase = .recording }
      transcript = words
    case let .level(rms):
      levels.set(rms)
    }
  }

  /// The recording ended: its words land after what was typed, then it sends if asked.
  private func land(send: Bool) {
    let words = transcript
    endSession()
    let draft = readDraft()
    let combined = ShareDictationText.combined(draft: draft, transcript: words)
    if combined != draft { writeDraft(combined) }
    if send { onSendReady() }
  }

  private func discard() {
    guard isActive || hold != nil else { return }
    let id = activeID
    streamTask?.cancel()
    endSession()
    if let id { client.cancel(id) }
  }

  private func endSession() {
    activeID = nil
    streamTask = nil
    phase = .idle
    hold = nil
    transcript = ""
    levels.set(0)
  }

  private func play(_ kind: Feedback.Kind) {
    feedback = Feedback(count: feedback.count &+ 1, kind: kind)
  }

  static func userMessage(for error: Error) -> String {
    if let known = error as? ShareDictationError, let description = known.errorDescription {
      return description
    }
    return ShareDictationError.audioUnavailable.errorDescription!
  }
}
