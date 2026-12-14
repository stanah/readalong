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
  private var pcm: AVAudioPCMBuffer? = nil
  private var floor: Float = 0
  // Sustained periodic energy across adjacent 40 ms frames distinguishes voiced
  // syllables from isolated impacts. Only used for short, ambiguous transcripts.
  static func voicedRun(_ pcm: AVAudioPCMBuffer, floor: Float) -> Int {
    guard let data = pcm.floatChannelData else { return Int.max }
    let rate = Int(pcm.format.sampleRate)
    let hop = rate / 50
    let window = 2 * hop
    guard hop > 0, Int(pcm.frameLength) >= window else { return 0 }
    var best = 0, run = 0
    let threshold = max(0.00012, floor * 1.8)
    for offset in stride(from: 0, through: Int(pcm.frameLength) - window, by: hop) {
      let p = data[0] + offset
      var energy: Float = 0
      for i in 0..<window { energy += p[i] * p[i] }
      var voiced = false
      if energy > Float(window) * threshold * threshold {
        for lag in stride(from: rate / 400, through: rate / 75, by: 2) {
          var xy: Float = 0, power: Float = 0
          for i in lag..<window {
            let x = p[i], y = p[i - lag]
            xy += x * y
            power += x * x + y * y
          }
          if 2 * xy > 0.60 * power { voiced = true; break }
        }
      }
      run = voiced ? run + 1 : 0
      if run >= 5 { return run }
      best = max(best, run)
    }
    return best
  }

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
    return SpeechGate(isQuiet: quiet, weak: weak, pcm: pcm, floor: floor)
  }

  func filter(_ turns: [Utterance]) -> [Utterance] {
    guard !isQuiet else { return [] }
    if turns.count == 1, let pcm, Double(pcm.frameLength) >= 3 * pcm.format.sampleRate,
      ["はい","ごめん","うん","すみません"].contains(turns[0].text.filter { !$0.isWhitespace && !$0.isPunctuation }),
      Self.voicedRun(pcm, floor: floor) < 5 { return [] }
    guard weak else { return turns }
    return turns.filter { turn in
      let text = turn.text.filter { !$0.isWhitespace && !$0.isPunctuation }
      let rest = ["ご視聴ありがとうございました", "ご視聴ありがとうございます", "次回予告"]
        .reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
      return !rest.isEmpty
    }
  }
}
