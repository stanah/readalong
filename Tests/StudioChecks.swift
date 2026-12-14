import Foundation

enum StudioChecks {
  @MainActor static func run(in root: URL) async throws {
    func turn(_ n: Int, _ text: String) -> Utterance {
      Utterance(at: Double(n), until: Double(n + 1), track: .mic, text: text)
    }
    for question in [
      "いつ動くんですかね。", "つながってるのかな", "どういうトリガーで走る",
      "まず何を確認すれば良いでしょうか。", "調べてください", "何人？",
    ] {
      precondition(AssistQueue.isQuestion(question), question)
    }
    precondition(!AssistQueue.isQuestion("議題を紹介します。"))
    let folder = try Session.make(in: root)
    let cli = root.appendingPathComponent("studio-fixture")
    try put(
      """
      #!/bin/sh
      request=$(cat)
      case "$request" in
        *"以前の音声"*) exit 75 ;;
        *READALONG_OK*) echo READALONG_OK; exit 0 ;;
      esac
      case "$*" in
        *"--model haiku"*)
          case "$request" in
            *"最後の発言"*) echo '{"topics": [{"title": "議題2", "point": "最後に追加した要点"}]}' ;;
            *"変更箇所"*) echo '{"topics": [{"title": "議題1", "point": "追記した要点"}]}' ;;
            *) echo '{"topics": [{"title": "議題0", "point": "初回の要点"}]}' ;;
          esac ;;
        *"--model sonnet"*)
          case "$request" in
            *"何人ですかね"*) echo '{"kind":"answer","message":"定員は30人です。","quote":"何人ですかね","confidence":"high"}' ;;
            *) echo '{"kind":"none"}' ;;
          esac ;;
        *) exit 11 ;;
      esac
      """, cli)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    // Exercise the same start and stop path as a live session. There is no
    // window and no manual tick. Meter updates arrive faster than the clock.
    let live = Studio()
    live.opt = Options()
    live.opt.interval = 1
    live.opt.claude = cli.path
    live.session = try Session.make(in: root)
    live.toggleAI(true)
    live.enterRecording()
    let prompt = turn(0, "定員は何人ですかね。")
    live.accept([prompt])
    let started = Recorder.now
    var meterUpdates = 0
    while Recorder.now - started < 8 {
      live.levels[.mic] = Float(meterUpdates % 10) / 10
      meterUpdates += 1
      try await Task.sleep(nanoseconds: 120_000_000)
      if live.latestNote != nil && live.elapsed >= 1 { break }
    }
    precondition(live.state == .recording && meterUpdates >= 5)
    precondition(live.elapsed >= 1 && live.elapsed <= Recorder.now - started + 0.5)
    precondition(live.results.map(\.kind) == ["answer", "summary"], live.aiError)
    precondition(live.latestNote?.coveredIDs == [prompt.id])
    let tail = turn(2, "最後の発言です。")
    live.accept([tail])
    await live.stop()
    for _ in 0..<200 {
      if live.latestNote?.coveredIDs == [tail.id] { break }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    precondition(live.latestNote?.coveredIDs == [tail.id] && !live.locked, live.aiError)
    live.clear()
    try await Task.sleep(nanoseconds: 700_000_000)
    precondition(live.state == .ready && live.elapsed == 0 && live.results.isEmpty)
    live.session = try Session.make(in: root)
    live.enterRecording()
    live.accept([turn(0, "定員は何人ですかね。")])
    try await Task.sleep(nanoseconds: 750_000_000)
    live.pause()
    let pausedAt = live.elapsed
    try await Task.sleep(nanoseconds: 900_000_000)
    precondition(live.elapsed > pausedAt && live.state == .paused)
    live.pause()
    await live.stop()
    precondition(live.elapsed >= 1.5 && live.results.isEmpty && !live.enabled)
    live.clear()
    print("PASS: live clock, automatic responses, final drain, reset, pause and offline restart")

    let s = Studio()
    s.opt = Options()
    s.opt.claude = cli.path
    precondition(s.opt.interval == 30)
    s.session = folder
    s.draft.brief = "会場の定員は30人です。"
    s.state = .review
    s.accept([turn(1, "以前の音声")])
    s.tick()
    precondition(!s.checking && !s.writing)
    s.toggleAI(true)
    precondition(s.connectionStatus == "未確認")
    @MainActor func finish() async throws {
      for _ in 0..<500 {
        if !(s.pinging || s.writing || s.checking) { return }
        try await Task.sleep(nanoseconds: 20_000_000)
      }
      preconditionFailure("mock timeout")
    }
    s.testConnection()
    try await finish()
    precondition(s.connectionStatus == "応答あり")
    let first = turn(2, "定員は何人ですかね。")
    let later = (3...12).map { turn($0, "別の発言 \($0)") }
    s.accept([first] + later)
    s.tick()
    precondition(s.writing && !s.checking)
    s.accept([turn(13, "変更箇所を共有します。")])
    try await finish()
    precondition(s.latestNote?.coveredIDs?.count == 11)
    s.tick()
    try await finish()
    precondition(s.latestNote?.coveredIDs?.count == 1)
    s.tick()
    precondition(s.checking && !s.writing)
    try await finish()
    precondition(s.results.last?.at == first.at && s.results.last?.kind == "answer", s.aiError)
    precondition(s.noteText.contains("初回の要点") && s.noteText.contains("追記した要点"))
    for _ in 0..<2 {
      s.tick()
      try await finish()
    }
    precondition(s.assistStatus.contains("該当なし"))
    s.opt.interval = 0
    let resultCount = s.results.count
    s.accept([turn(14, "開催場所はどこでしょうか。")])
    s.tick()
    try await finish()
    precondition(s.results.count == resultCount && s.assistStatus.contains("該当なし"))
    s.setLiveChecks(false)
    s.accept([turn(15, "教えてください")])
    s.setLiveChecks(true)
    s.tick()
    precondition(!s.checking && !s.writing)
    let failure = root.appendingPathComponent("bad-connection")
    try put("#!/bin/sh\nexit 1\n", failure)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: failure.path)
    s.opt.claude = failure.path
    s.accept([turn(16, "次回の日付はいつですか？")])
    s.tick()
    try await finish()
    precondition(!s.aiError.isEmpty && s.assistStatus.contains("再試行"))
    s.opt.claude = cli.path
    s.testConnection()
    try await finish()
    s.tick()
    try await finish()
    precondition(s.results.count == resultCount && s.assistStatus.contains("該当なし") && s.aiError.isEmpty)
    for t in s.turns { try append(t, folder.transcript) }
    let events = folder.dir.appendingPathComponent("events.jsonl")
    let recorded: [Activity] = try readRows(events)
    precondition(recorded.contains { $0.stage == "assist.question" && $0.result == "answer" })
    let trace = try String(contentsOf: events, encoding: .utf8)
    precondition(!trace.contains("定員") && !trace.contains(cli.path) && !trace.contains("以前の音声"))
    let before = s.noteText
    s.restore(folder.dir)
    precondition(!s.enabled && s.noteText == before)
    s.toggleAI(true)
    s.tick()
    precondition(!s.checking && !s.writing && s.aiError.isEmpty)
    s.disconnect()
    print(
      "PASS: spoken questions, six-turn context, deferred and failed checks, ping, incremental notes, privacy and restore"
    )
  }
}
