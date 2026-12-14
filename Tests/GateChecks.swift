import AVFoundation
import Foundation

enum GateChecks {
  static func run(in root: URL) throws {
    let session = try Session.make(in: root)
    // Ten millisecond capture callbacks exercise windows spanning buffers.
    func tone(_ gain: Float) -> AVAudioPCMBuffer {
      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
      let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
      pcm.frameLength = 480
      for i in 0..<480 {
        pcm.floatChannelData![0][i] = gain * Float(sin(2 * Double.pi * Double(i) / 120))
      }
      return pcm
    }
    let silent = tone(0), voice = tone(0.08), soft = tone(0.0008), hum = tone(0.003)
    var clips = [Clip]()
    let mic = TrackWriter(.mic, session) { clips.append($0) }
    let teams = TrackWriter(.teams, session) { clips.append($0) }
    for i in 0..<320 {
      let talking = i < 100 || (120..<200).contains(i)
      let time = Double(i) / 100
      try mic.write(talking ? voice : hum, at: time + 0.035)
      try teams.write(voice, at: time)
      if i == 240 { precondition(clips.isEmpty) }
      if i == 270 { precondition(clips.count == 1 && clips.first?.track == .mic) }
    }
    try mic.flush()
    try teams.flush()
    let files: [Clip] = try readRows(session.index)
    let parts = files.filter { $0.track == .mic }
    precondition(parts.count == 2 && abs(parts[0].duration - 2.64) < 0.001)
    precondition(abs(parts[0].start - 0.035) < 0.001 && abs(parts[1].start - 2.675) < 0.001)
    precondition(files.last?.track == .teams && files.last?.start == 0)
    for track in Track.allCases {
      var samples: Int64 = 0
      for clip in files where clip.track == track {
        let file = try AVAudioFile(forReading: session.dir.appendingPathComponent(clip.file))
        samples += file.length
      }
      precondition(samples == 320 * 480)
    }
    func inspect(_ signal: AVAudioPCMBuffer, ticks: Int, background: AVAudioPCMBuffer) throws
      -> SpeechGate
    {
      var saved = [Clip]()
      let writer = TrackWriter(.mic, session) { saved.append($0) }
      for i in 0..<120 {
        try writer.write(i < ticks ? signal : background, at: Double(i) / 100)
      }
      try writer.flush()
      let wav = root.appendingPathComponent(UUID().uuidString + ".wav")
      try Transcriber.wave(session.dir.appendingPathComponent(saved[0].file), wav)
      return try SpeechGate.inspect(wav)
    }
    let silence = try inspect(silent, ticks: 120, background: silent)
    let click = try inspect(voice, ticks: 1, background: silent)
    let steady = try inspect(soft, ticks: 120, background: silent)
    let quietVoice = try inspect(soft, ticks: 60, background: silent)
    let regular = try inspect(voice, ticks: 60, background: hum)
    let noise = try inspect(hum, ticks: 120, background: silent)
    precondition(silence.isQuiet && click.isQuiet && steady.isQuiet)
    precondition(!quietVoice.isQuiet && !regular.isQuiet && !noise.isQuiet)
    let turns = ["ご視聴ありがとうございました。ご視聴ありがとうございました！", "次回予告", "次回予告の表示を修正する。"]
      .map { Utterance(at: 0, until: 1, track: .mic, text: $0) }
    precondition(silence.filter(turns).isEmpty)
    precondition(noise.filter(turns).map(\.id) == [turns[2].id])
    precondition(regular.filter(turns).map(\.id) == turns.map(\.id))
    precondition(quietVoice.filter([turns[2]]).first?.text == turns[2].text)
    let reply = [Utterance(at: 0, until: 1, track: .mic, text: "はい。")]
    precondition(regular.filter(reply).count == 1)
    for sustained in [false, true] {
      let wav = root.appendingPathComponent(UUID().uuidString + ".wav")
      do {
        let file = try AVAudioFile(forWriting: wav, settings: voice.format.settings)
        for i in 0..<400 {
          try file.write(from: sustained && i < 60 ? soft : (i % 20 == 0 ? voice : silent))
        }
      }
      let gate = try SpeechGate.inspect(wav)
      precondition(!gate.isQuiet && gate.filter(reply).count == (sustained ? 1 : 0))
    }
    print("PASS: pause cuts, independent clocks, all frames saved, quiet voice and noise handling")
  }
}
