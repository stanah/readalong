import AVFoundation
import Foundation

enum SpeechSampleChecks {
  static func run(in root: URL) throws {
    typealias Sample = Recorder.SpeechSample
    precondition(Sample.japanese.matches("今日の 会議では、来月の体験会について相談します。"))
    precondition(!Sample.japanese.matches("ask what you can do for your country"))
    precondition(Sample.english.matches("your country"))
    precondition(
      Sample.fallback(japaneseOnly: true, wantsJapanese: true, hasEnglish: true) == .modelOnly)
    precondition(
      Sample.fallback(japaneseOnly: false, wantsJapanese: true, hasEnglish: true)
        == .englishFallback)
    precondition(
      Sample.fallback(japaneseOnly: false, wantsJapanese: false, hasEnglish: true) == .english)
    precondition(
      Sample.fallback(japaneseOnly: false, wantsJapanese: false, hasEnglish: false) == .modelOnly)
    let session = try Session.make(in: root)
    let clips = try Recorder.checkSelection(Sample.tone(), in: session, opt: Options())
    guard let clip = clips.first else { preconditionFailure("test tone not stored") }
    let wav = session.dir.appendingPathComponent("sample.wav")
    try Transcriber.wave(session.dir.appendingPathComponent(clip.file), wav)
    let signal = try SpeechGate.inspect(wav)
    precondition(!signal.isQuiet && clip.duration > 0.99 && clip.peak > 0.05)
    print("PASS: Japanese speech sample, multilingual fallback, Japanese-only decoder probe")
  }
}
