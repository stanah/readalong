import AVFoundation
import Foundation

enum UpdateChecks {
  static func run(in root: URL) throws {
    let session = try Session.make(in: root)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    var measured: [Float] = []
    let recorder = Recorder(
      session: session, onClip: { _ in }, onFailure: { preconditionFailure($0) },
      onLevel: { _, peak in measured.append(peak) })
    recorder.arm([.teams])
    for i in 0..<16 {
      let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
      pcm.frameLength = 480
      for c in 0..<2 {
        for j in 0..<480 { pcm.floatChannelData![c][j] = (c == 1 && i == 4 && j == 80) ? 0.013 : 0 }
      }
      recorder.store(pcm, track: .teams, at: Double(i) / 100)
    }
    try recorder.setPaused(true)
    precondition(measured.count == 2 && measured[0] == 0 && measured[1] > 0.012)
    let t = Utterance(at: 4, until: 8, track: .mic, text: "接続しているんですかね。")
    func match(_ quote: String?, _ kind: String) -> Advice? {
      Review(kind: kind, quote: quote, message: "確認します。").validate(
        snapshot: nil, turns: [t], question: "", model: "test", now: 20, focus: t)
    }
    precondition(match(nil, "answer")?.quote == t.text)
    precondition(match("接続しているんですかね？", "answer")?.quote == t.text)
    precondition(match("まったく違う引用", "answer") == nil)
    precondition(match(nil, "correction") == nil)
    precondition(match("接続しているんですかね？", "correction") == nil)
    print("PASS: cross-channel peak hold, punctuated questions, strict evidence for corrections")
  }
}
