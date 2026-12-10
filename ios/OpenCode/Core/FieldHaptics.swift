import CoreHaptics
import UIKit

extension HapticsClient {
  /// The Resonance field's texture under a finger (`field`'s live value).
  @MainActor static func liveField(_ event: FieldHapticEvent) {
    LiveFieldHaptics.shared.play(event)
  }
}

/// The Resonance field under a finger, felt as a texture rather than a
/// control: a touch-down wakes one Core Haptics engine and a continuous
/// player whose intensity and sharpness follow the finger's speed and the
/// light beneath it, and a lift fades it out. A soft texture, never louder
/// than a light tap. Devices without Core Haptics get the vocabulary's
/// lightest feedback instead.
@MainActor
final class LiveFieldHaptics {
  fileprivate static let shared = LiveFieldHaptics()

  private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
  /// The one engine, made on the first touch-down and started again after it stops.
  private var engine: CHHapticEngine?
  private var isRunning = false
  /// The continuous player this finger started; nil between touches.
  private var texturePlayer: (any CHHapticPatternPlayer)?
  /// The fallback's last grain, so a fast drag ticks no faster than 0.08 s.
  private var lastCrossed: ContinuousClock.Instant?

  /// One finger's event on the field.
  func play(_ event: FieldHapticEvent) {
    caption(event)
    guard canPlay else { return }
    guard supportsHaptics else {
      fallback(event)
      return
    }
    switch event {
    case .prepare:
      _ = start()
    case let .touchDown(strength):
      touchDown(strength)
    case let .drag(speed, strength):
      drag(speed: speed, strength: strength)
    case let .crossed(strength):
      crossed(strength)
    case let .lift(moved):
      lift(moved: moved)
    }
  }

  /// Nothing plays while the app isn't active, or in a lab run whose
  /// recordings stand in for the haptics (`LiveHaptics`'s rule).
  private var canPlay: Bool {
    UIApplication.shared.applicationState == .active && !isLabRunWithoutHardwareHaptics
  }

  private var isLabRunWithoutHardwareHaptics: Bool {
#if DEBUG
    let env = ProcessInfo.processInfo.environment
    if env["OPENCODE_LAB_VOICE_HAPTICS"] != nil { return false }
    return VoiceLabDemo.isEnabled || VoiceLabDemo.hasStandInServer || env["OPENCODE_LAB_SERVER_URL"] != nil
#else
    return false
#endif
  }

  // MARK: Core Haptics

  /// A soft, low tap, and the texture wakes silent under the finger.
  private func touchDown(_ strength: Double) {
    guard let engine = start() else { return }
    tap(intensity: 0.3 + 0.3 * strength, sharpness: 0.25, on: engine)
    startTexture(on: engine)
  }

  /// The texture's intensity and sharpness follow the finger's speed and the
  /// light beneath it.
  private func drag(speed: Double, strength: Double) {
    guard let texturePlayer else { return }
    let pace = min(1, speed / ResonanceTunables.textureSpeed.value)
    perform {
      try texturePlayer.sendParameters([
        CHHapticDynamicParameter(
          parameterID: .hapticIntensityControl,
          value: Float(min(0.55, (0.15 + 0.55 * strength) * pace)),
          relativeTime: 0
        ),
        CHHapticDynamicParameter(
          parameterID: .hapticSharpnessControl,
          value: Float(0.15 + 0.35 * pace),
          relativeTime: 0
        ),
      ], atTime: CHHapticTimeImmediate)
    }
  }

  /// One fine grain as the finger crosses a wave's crest.
  private func crossed(_ strength: Double) {
    guard let engine = start() else { return }
    tap(intensity: 0.22 + 0.4 * strength, sharpness: 0.6, on: engine)
  }

  /// The texture fades over 0.1 s, with a release tap if the finger moved.
  private func lift(moved: Bool) {
    if let engine, let texturePlayer {
      self.texturePlayer = nil
      perform {
        try texturePlayer.sendParameters([
          CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)
        ], atTime: CHHapticTimeImmediate)
      }
      perform {
        try texturePlayer.stop(atTime: engine.currentTime + 0.1)
      }
    }
    guard moved, isRunning, let engine else { return }
    tap(intensity: 0.35, sharpness: 0.15, on: engine)
  }

  /// The engine, made when the field appears (or on the first touch-down), started again after a stop.
  private func start() -> CHHapticEngine? {
    if engine == nil { engine = makeEngine() }
    guard let engine else { return nil }
    if !isRunning {
      do {
        try engine.start()
        isRunning = true
      } catch {
        logFailure(error)
        return nil
      }
    }
    return engine
  }

  private func makeEngine() -> CHHapticEngine? {
    do {
      let engine = try CHHapticEngine()
      engine.playsHapticsOnly = true
      engine.isAutoShutdownEnabled = true
      // Both arrive off the main thread.
      engine.stoppedHandler = { [weak self] _ in
        Task { @MainActor in self?.stopped() }
      }
      engine.resetHandler = { [weak self] in
        Task { @MainActor in self?.reset() }
      }
      return engine
    } catch {
      logFailure(error)
      return nil
    }
  }

  private func stopped() {
    isRunning = false
    texturePlayer = nil
  }

  /// The haptic server restarted: the players are gone, so the engine starts
  /// again for the next touch.
  private func reset() {
    stopped()
    guard let engine else { return }
    do {
      try engine.start()
      isRunning = true
    } catch {
      logFailure(error)
    }
  }

  /// A full-intensity 30 s event, silent until the finger moves it.
  private func startTexture(on engine: CHHapticEngine) {
    // A touch whose lift never came leaves no texture running under the next.
    if let texturePlayer {
      self.texturePlayer = nil
      perform { try texturePlayer.stop(atTime: CHHapticTimeImmediate) }
    }
    perform {
      let player = try engine.makePlayer(with: CHHapticPattern(events: [
        CHHapticEvent(
          eventType: .hapticContinuous,
          parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.3),
          ],
          relativeTime: 0,
          duration: 30
        )
      ], parameters: []))
      try player.sendParameters([
        CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)
      ], atTime: CHHapticTimeImmediate)
      try player.start(atTime: CHHapticTimeImmediate)
      texturePlayer = player
    }
  }

  private func tap(intensity: Double, sharpness: Double, on engine: CHHapticEngine) {
    perform {
      let player = try engine.makePlayer(with: CHHapticPattern(events: [
        CHHapticEvent(
          eventType: .hapticTransient,
          parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness)),
          ],
          relativeTime: 0
        )
      ], parameters: []))
      try player.start(atTime: CHHapticTimeImmediate)
    }
  }

  /// A Core Haptics call that may fail: that event is dropped quietly, and
  /// only the error's code is logged.
  private func perform(_ body: () throws -> Void) {
    do {
      try body()
    } catch {
      logFailure(error)
    }
  }

  private func logFailure(_ error: any Error) {
    AppLog.app.error("Couldn’t play field haptics (\((error as NSError).code))")
  }

  // MARK: Without Core Haptics

  /// The vocabulary's lightest feedback: a light tap as the finger lands, and
  /// a selection tick per crest, no faster than 0.08 s.
  private func fallback(_ event: FieldHapticEvent) {
    switch event {
    case .prepare:
      LiveHaptics.shared.prepare(Haptic.lightTap.feedback)
    case .touchDown:
      LiveHaptics.shared.play(.lightTap)
    case .crossed:
      let now = ContinuousClock.now
      if let lastCrossed, now - lastCrossed < .milliseconds(80) { return }
      lastCrossed = now
      LiveHaptics.shared.play(.selection)
    case .drag, .lift:
      break
    }
  }

  /// What a lab recording shows, since haptics can't be recorded.
  private func caption(_ event: FieldHapticEvent) {
#if DEBUG
    switch event {
    case .touchDown: HapticLabCaption.show("field.touchDown")
    case .crossed: HapticLabCaption.show("field.crossed")
    case .lift: HapticLabCaption.show("field.lift")
    case .drag, .prepare: break
    }
#endif
  }
}
