import AVFAudio
import Foundation
import Synchronization

// Compiled into both OpenCode and OpenCodeShare: the meter `DotScopeView`'s
// dictation mode and the hold circle follow.

/// The microphone's live level while dictating, for the recording button's
/// halo. Kept outside TCA, like `VoiceAudioLevels`, so per-buffer updates
/// never become store actions.
nonisolated final class DictationLevels: Sendable {
  static let shared = DictationLevels()
  private let value = Mutex<Float>(0)

  /// 0 (silence) to 1 (loud speech).
  var level: Float { value.withLock { $0 } }

  func update(_ buffer: AVAudioPCMBuffer) {
    guard buffer.frameLength > 0 else { return }
    set(Self.level(of: buffer))
  }

  /// A buffer's RMS speech energy (Float32 or Int16) across the same
  /// −48…−12 dB window as the voice call's meter, in `0...1`.
  static func level(of buffer: AVAudioPCMBuffer) -> Float {
    let frames = Int(buffer.frameLength)
    guard frames > 0 else { return 0 }
    var sumSquares: Float = 0
    if let floats = buffer.floatChannelData?[0] {
      for index in 0..<frames { sumSquares += floats[index] * floats[index] }
    } else if let ints = buffer.int16ChannelData?[0] {
      for index in 0..<frames {
        let sample = Float(ints[index]) / 32_768
        sumSquares += sample * sample
      }
    } else {
      return 0
    }
    return normalizedDecibels(rms: sqrt(sumSquares / Float(frames)))
  }

  /// Maps linear RMS energy across the −48…−12 dB speech window into `0...1`.
  static func normalizedDecibels(rms: Float) -> Float {
    let db = 20 * log10(rms + 1e-6)
    return max(0, min(1, (db + 48) / 36))
  }

  func set(_ level: Float) {
    value.withLock { $0 = max(0, min(1, level)) }
  }
}
