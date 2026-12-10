import AVFoundation
import Dependencies

/// File playback's OS operations, injectable without opening audio hardware.
nonisolated struct MediaPlaybackAudio: Sendable {
  /// `shared` when a call or dictation already holds the session.
  var activate: @Sendable (_ shared: Bool) throws -> Void
  var deactivate: @Sendable () throws -> Void
  /// Where activation and release run, in order. Both can block for a
  /// while, so the live one is never the main thread.
  var perform: @Sendable (@escaping @Sendable () -> Void) -> Void = { $0() }
  var play: @MainActor @Sendable (AVPlayer) -> Void = { $0.play() }

  private static let queue = DispatchQueue(label: "ai.opencode.media-audio", qos: .userInitiated)

  static let live = Self(
    activate: { shared in
      let session = AVAudioSession.sharedInstance()
      // Joins a call's or dictation's play-and-record rather than switching
      // the category under their microphone.
      if !shared { try session.setCategory(.playback, mode: .moviePlayback) }
      try session.setActive(true)
    },
    deactivate: { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) },
    perform: { queue.async(execute: $0) },
    play: { $0.play() }
  )
}

nonisolated extension MediaPlaybackAudio: DependencyKey {
  static let liveValue = Self.live
  static let testValue = Self(
    activate: { _ in },
    deactivate: {},
    perform: { $0() },
    play: { _ in }
  )
}

nonisolated extension DependencyValues {
  var mediaPlaybackAudio: MediaPlaybackAudio {
    get { self[MediaPlaybackAudio.self] }
    set { self[MediaPlaybackAudio.self] = newValue }
  }
}
