import AVFoundation
import Foundation

// One detector per input, with a 20 ms window spanning capture callbacks.
// A pause is relative to the recent loudest level and the local noise floor.
struct SpeechActivity {
  private(set) var levels = [Float]()
  private var energy: Float = 0, high: Float = 0, low: Float = 1
  private var frames = 0, active = 0, trailing = 0

  // Wait 640 ms at a phrase end. Group very short replies, and allow a
  // shorter breath to finish a long phrase before the 12 s fallback.
  var atPause: Bool {
    levels.count >= 80 && active >= 6 && trailing >= (levels.count >= 450 ? 18 : 32)
  }

  mutating func consume(_ pcm: AVAudioPCMBuffer) -> Float {
    guard let samples = pcm.floatChannelData else { return 1 }
    let width = max(1, Int(pcm.format.sampleRate / 50))
    let step = pcm.stride, channels = Int(pcm.format.channelCount)
    var peak: Float = 0
    for i in 0..<Int(pcm.frameLength) {
      // Do not cancel opposite-phase stereo channels.
      var value = abs(samples[0][i * step])
      for channel in 1..<channels { value = max(value, abs(samples[channel][i * step])) }
      peak = max(peak, value)
      energy += value * value
      frames += 1
      if frames == width {
        let rms = (energy / Float(frames)).squareRoot()
        levels.append(rms)
        high = max(rms, high * 0.994)
        low = min(rms, max(0.00008, low * 1.01))
        let threshold = max(0.00016, high * 0.08, min(low * 2, high * 0.4))
        if rms > threshold {
          active += 1
          trailing = 0
        } else {
          trailing += 1
        }
        energy = 0
        frames = 0
      }
    }
    return peak
  }
}

struct SpeechGate {
  let isQuiet: Bool
  private let weak: Bool

  // Inspect the local mono WAV used for recognition, including when replaying
  // older recordings. No changes to either the original CAF or the WAV.
  static func inspect(_ wav: URL) throws -> SpeechGate {
    let file = try AVAudioFile(forReading: wav)
    guard file.length > 0, file.length < Int64(file.processingFormat.sampleRate * 30),
      let pcm = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
    else { throw Problem("文字起こし用の音声の長さを確認できません。") }
    try file.read(into: pcm)
    var activity = SpeechActivity()
    _ = activity.consume(pcm)
    let levels = activity.levels.sorted()
    guard levels.count >= 4 else { return SpeechGate(isQuiet: true, weak: true) }
    // Use the fourth loudest window so that a brief click cannot wake ASR.
    // Quiet but varying signals are kept. Only near-silence or very faint,
    // steady background noise is safe to skip entirely.
    let signal = levels[levels.count - 4]
    let floor = levels[levels.count / 10]
    let quiet = signal < 0.00012 || (signal < 0.001 && signal < floor * 1.4)
    let weak = signal < floor * 1.8 || levels.filter { $0 >= 0.00012 }.count < 12
    return SpeechGate(isQuiet: quiet, weak: weak)
  }

  func filter(_ turns: [Utterance]) -> [Utterance] {
    guard !isQuiet else { return [] }
    guard weak else { return turns }
    return turns.filter { turn in
      let text = turn.text.filter { !$0.isWhitespace && !$0.isPunctuation }
      let rest = ["ご視聴ありがとうございました", "ご視聴ありがとうございます", "次回予告"]
        .reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
      return !rest.isEmpty
    }
  }
}
