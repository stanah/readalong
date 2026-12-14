import AVFoundation
import Foundation

@main struct Checks {
  @MainActor static func main() async throws {
    let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try privateFolder(root)
    defer { try? fs.removeItem(at: root) }
    try await DebugChecks.run(in: root)
    let session = try Session.make(in: root)
    var jobs = [Clip]()
    let writer = TrackWriter(.teams, session) { jobs.append($0) }
    let mic = TrackWriter(.mic, session) { jobs.append($0) }
    for n in 0..<14 {
      let pcm = AVAudioPCMBuffer(
        pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!,
        frameCapacity: 48000)!
      pcm.frameLength = 48000
      for ch in 0..<2 {
        for i in 0..<48000 {
          pcm.floatChannelData![ch][i] = Float(0.4 * sin(2 * Double.pi * 440 * Double(i) / 48000))
        }
      }
      try writer.write(pcm, at: Double(n))
      if n < 3 || n > 10 { try mic.write(pcm, at: Double(n) + 0.02) }
    }
    try writer.flush()
    try mic.flush()
    precondition(jobs.count == 4)
    let clips: [Clip] = try readRows(session.index)
    precondition(clips.filter { $0.track == .mic }.count == 2)
    let clip = clips.first(where: { $0.track == .teams })!
    precondition(clip.duration == 12 && clip.peak > 0.38)
    let wave = root.appendingPathComponent("audio.wav")
    try Transcriber.wave(session.dir.appendingPathComponent(clip.file), wave)
    let audio = try AVAudioFile(forReading: wave)
    precondition(
      audio.fileFormat.sampleRate == 16000 && audio.fileFormat.channelCount == 1
        && abs(audio.length - 192000) < 50)
    let combined = root.appendingPathComponent("combined.wav")
    try Transcriber.wave(clips.filter { $0.track == .teams }.map {
      session.dir.appendingPathComponent($0.file)
    }, combined)
    let joined = try AVAudioFile(forReading: combined)
    precondition(abs(joined.length - 224000) < 100)
    print("PASS: two tracks, CAF, gaps, 12 s rollover, 48k stereo to 16k mono WAV")
    let json = #"{"transcription":[{"offsets":{"from":12,"to":2200},"text":" この処理で確定する。 "}]}"#
    let turns = try JSONDecoder().decode(WhisperResult.self, from: Data(json.utf8)).turns(
      clip: clip)
    precondition(turns[0].at == 0.012 && turns[0].text == "この処理で確定する。")
    try append(turns[0], session.transcript)
    let recovered: [Utterance] = try readRows(session.transcript)
    precondition(recovered.count == 1)
    let sources = root.appendingPathComponent("Sources")
    try privateFolder(sources)
    try put("fn example() {\n    Ok(hash)\n}\n", sources.appendingPathComponent("main.rs"))
    let local = Snapshot(root: sources, files: ["main.rs"], revision: "1234567")
    func assess(
      _ line: Int, _ src: String, _ quote: String, _ confidence: String = "high",
      file: String = "main.rs"
    ) -> Advice? {
      Review(
        kind: "correction", quote: quote, message: "まだ断定できません。", file: file, line: line,
        excerpt: src, confidence: confidence
      ).validate(snapshot: local, turns: turns, question: "", model: "sonnet", now: 0)
    }
    let claim = turns[0].text
    let valid = assess(2, "Ok(hash)", claim)!
    precondition(valid.kind == "correction" && valid.location.contains(":2"))
    precondition(assess(1, "Ok(hash)", claim)?.kind == "check")
    precondition(assess(2, "Ok(receipt)", claim)?.kind == "check")
    precondition(assess(2, "Ok(hash)", claim, "low")?.kind == "check")
    precondition(assess(2, "Ok(hash)", claim, file: "../main.rs")?.kind == "check")
    precondition(assess(2, "Ok(hash)", "他の発言") == nil)
    let none = try Review.parse(#"{"kind":"none"}"#)
    precondition(none.kind == "none")
    try session.notes(turns, [valid])
    let md = try String(contentsOf: session.md, encoding: .utf8)
    precondition(md.contains("main.rs:2") && md.contains("この処理で確定する。"))
    print("PASS: transcript, evidence gates, uncertain and unquoted claims, Markdown")
    let mock = root.appendingPathComponent("claude-mock")
    try put(
      """
      #!/bin/sh
      input=$(cat)
      case "$input" in
        *"この処理で確定する。"*) ;;
        *) exit 22 ;;
      esac
      case "$*" in
        *"--model sonnet"*) echo '{"kind":"correction","quote":"この処理で確定する。","message":"確認","file":"main.rs","line":2,"excerpt":"Ok(hash)","confidence":"high"}' ;;
        *"--model haiku"*) echo '{"topics": [{"title": "議題3", "point": "書記の要約"}]}' ;;
        *) exit 33 ;;
      esac
      """, mock)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mock.path)
    var cfg = Options()
    cfg.claude = mock.path
    for scribe in [true, false] {
      let result = try Advisor.ask(
        turns, snapshot: local, scribe: scribe, question: "", prior: "", opt: cfg, child: Child())
      precondition(result.advice?.kind == (scribe ? "summary" : "correction"))
    }
    print("PASS: separate models and stdin contracts with stub CLI")
    try GateChecks.run(in: root)
    try UpdateChecks.run(in: root)
    try UpgradeChecks.run(in: root)
    try await ModelDownloadChecks.run(in: root)
    try SpeechSampleChecks.run(in: root)
    try CatalogChecks.run(in: root)
    AssistQueueChecks.run()
    MeetingMemoryChecks.run()
    try await StudioChecks.run(in: root)
    try await ConversationChecks.run(in: root)
    try ContextChecks.run(in: root)
    try FolderChecks.run(in: root)
    let presets = ContextPresets(in: root)
    var sample = MeetingContext(title: "週次レビュー", brief: "前回の宿題を確認する。")
    sample.add([sources, sources, root])
    precondition(sample.folders == [sources.path, root.path])
    let first = try presets.store(sample)
    precondition(first == [sample])
    sample.brief = "変更後の予定を確認する。"
    let updated = try presets.store(sample)
    precondition(updated == [sample])
    let studio = Studio()
    studio.draft = sample
    studio.showDemo()
    precondition(studio.context != sample && studio.context.folders.count == 2)
    studio.advanceDemo()
    precondition(studio.results.last?.kind == "correction")
    studio.advanceDemo()
    precondition(studio.results.last?.source == studio.context.lines[1])
    studio.clear()
    precondition(studio.context == sample && !studio.enabled)
    studio.draft = MeetingContext()
    try session.saveContext(sample)
    studio.restore(session.dir)
    precondition(studio.context == sample && !studio.enabled)
    studio.clear()
    precondition(studio.context.isEmpty)
    let remaining = try presets.remove(sample.name)
    precondition(remaining.isEmpty)
    print("PASS: preset save, update, remove, dedup, demo, archive and fresh meeting isolation")
    if let raw = ProcessInfo.processInfo.environment["TEST_FOLDERS"] {
      let paths = raw.components(separatedBy: "\n")
      let s = try Snapshot.prepare(paths, child: Child())
      defer { try? fs.removeItem(at: s.root) }
      precondition(!s.files.isEmpty && s.guide.components(separatedBy: "\n").count == paths.count)
      print("PASS: \(s.files.count) reference files\n\(s.guide)")
    }
    let fixture = try AVAudioFile(forReading: wave)
    let pcm = AVAudioPCMBuffer(
      pcmFormat: fixture.processingFormat, frameCapacity: AVAudioFrameCount(fixture.length))!
    try fixture.read(into: pcm)
    for (teams, microphone) in [(false, true), (true, false), (true, true), (false, false)] {
      var settings = Options()
      settings.teams = teams
      settings.microphone = microphone
      precondition(settings.includes(.mic) == microphone && settings.includes(.teams) == teams)
      let testSession = try Session.make(in: root)
      if !settings.hasInput {
        do {
          _ = try Recorder.checkSelection(pcm, in: testSession, opt: settings)
          preconditionFailure("accepted empty capture")
        } catch is Problem {}
        continue
      }
      let recorded = try Recorder.checkSelection(pcm, in: testSession, opt: settings)
      precondition(recorded.contains { $0.track == .mic } == microphone)
      precondition(recorded.contains { $0.track == .teams } == teams)
      print("PASS: \(settings.inputName) saved exactly \(recorded.count) expected audio file(s)")
    }
    print("PASS: no inputs rejected")
  }
}
