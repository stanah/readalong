import Foundation

enum ConversationChecks {
  @MainActor static func run(in root: URL) async throws {
    func turn(_ n: Int, _ text: String) -> Utterance {
      Utterance(at: Double(n), until: Double(n + 1), track: .mic, text: text)
    }
    let cli = root.appendingPathComponent("conversation-fixture")
    try put(
      """
      #!/bin/sh
      request=$(cat)
      case "$request" in
        *OLD_CLIP*) exit 90 ;;
        *ASK_LATER*) case "$request" in
          *MEM_A*) ;; *) exit 91 ;;
          esac ;;
        *AFTER_RESET*) case "$request" in
          *MEM_A*|*MEM_OFF*|*MEM_MANUAL*|*DISABLED*|*IN_FLIGHT*) exit 92 ;;
          esac ;;
      esac
      case "$*" in
        *'--model haiku'*)
          current=$(printf '%s' "$request" | tail -1 | /usr/bin/plutil -extract conversation raw -o - -)
          case "$current" in
            *"時計の表示"*"時計を修正"*) echo '{"topics":[{"title":"計測","point":"正常に復帰"}]}' ;;
            *"時計の表示"*) case "$request" in
              *"SILENT_PAYLOAD"*) echo '{"topics":[{"title":"計測","point":"経過時間が不明","issue":"表示が止まる","quote":"時計の表示が固定されたまま"}]}' ;;
              *) exit 95 ;;
            esac ;;
            *"時計を修正"*) echo '{"topics":[{"title":"計測","point":"正常に復帰","decision":"修正済み"}]}' ;;
            *"FIRST_PAYLOAD"*) echo '{"topics": [{"title": "議題5", "point": "MEM_A"}]}' ;;
            *"MIXED_PAYLOAD"*) echo '{"topics": [{"title": "議題8", "point": "MEM_MANUAL"}]}' ;;
            *"SILENT_PAYLOAD"*) echo NO_UPDATE ;;
            *"DISABLED"*) echo '{"topics": [{"title": "議題9", "point": "MEM_OFF"}]}' ;;
            *"WRITER_PENDING"*) echo '{"topics": [{"title": "議題10", "point": "IN_FLIGHT"}]}' ;;
            *"NEW_NOTE"*) case "$request" in
              *MEM_A*) echo '{"topics": [{"title": "議題6", "point": "場所を変更。"}]}' ;;
              *) exit 93 ;;
            esac ;;
            *) echo '{"topics": [{"title": "議題7", "point": "更新事項"}]}' ;;
          esac ;;
        *'--model sonnet'*)
          case "$request" in
            *'表示が止まる'*) echo '{"kind":"check","confidence":"high","message":"開始時刻と表示時刻の差を確認","quote":"時計の表示が固定されたまま"}' ;;
            *'ASK_LATER'*) echo '{"kind":"answer","confidence":"high","message":"前回の決定を確認済み","quote":"ASK_LATER"}' ;;
            *'AFTER_RESET'*) echo '{"kind":"answer","confidence":"high","message":"新しい質問への回答","quote":"AFTER_RESET"}' ;;
            *'NO_BASIS'*) echo '{"kind":"check","confidence":"high","message":"情報不足","quote":"NO_BASIS"}' ;;
            *'WEAK_ANSWER'*) echo '{"kind":"answer","confidence":"low","message":"推測","quote":"WEAK_ANSWER"}' ;;
            *'VALID_FACT'*) echo '{"kind":"correction","confidence":"high","message":"日程を照合","quote":"VALID_FACT","file":"@context","line":1,"excerpt":"受付は水曜日までです。"}' ;;
            *'UNSUPPORTED'*) echo '{"kind":"correction","confidence":"high","message":"日程を照合","quote":"UNSUPPORTED","file":"@context","line":1,"excerpt":"受付は月曜日までです。"}' ;;
            *) echo '{"kind":"none"}' ;;
          esac ;;
        *) exit 94 ;;
      esac
      """, cli)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let s = Studio()
    s.opt = Options()
    s.opt.claude = cli.path
    s.session = try Session.make(in: root)
    s.state = .review
    s.toggleAI(true)
    @MainActor func finish() async throws {
      for _ in 0..<400 {
        if !s.writing && !s.checking {
          precondition(s.aiError.isEmpty && s.problem.isEmpty, s.aiError + s.problem)
          return
        }
        try await Task.sleep(nanoseconds: 20_000_000)
      }
      preconditionFailure("fixture timeout")
    }
    // Reprocessing a recording after opt-in must never auto-send older audio.
    s.accept([turn(0, "OLD_CLIP")], clipStart: 0)
    s.tick()
    precondition(!s.locked && !s.writing && !s.checking)
    s.accept([turn(1, "FIRST_PAYLOAD")])
    precondition(s.locked)
    s.tick()
    try await finish()
    precondition(s.noteText.contains("MEM_A"))
    s.accept((2...13).map { turn($0, "補足の発言 \($0)") } + [turn(14, "NEW_NOTE")])
    s.tick()
    try await finish()
    precondition(s.noteText.contains("場所を変更") && !s.locked)
    s.accept([turn(15, "SILENT_PAYLOAD")])
    s.tick()
    try await finish()
    precondition(s.results.count == 2 && !s.locked && s.scribeStatus.contains("新しい要点なし"))
    s.opt.interval = 0
    s.accept([turn(16, "ASK_LATER はいつですか？")])
    s.tick()
    try await finish()
    precondition(s.results.last?.text == "前回の決定を確認済み")
    s.setLiveChecks(false)
    s.opt.interval = 30
    s.accept([turn(17, "DISABLED")])
    s.tick()
    try await finish()
    precondition(s.noteText.contains("MEM_OFF"))
    s.accept([turn(18, "WRITER_PENDING")])
    s.tick()
    precondition(s.writing)
    s.setLiveChecks(true)
    try await finish()
    precondition(s.noteText.contains("IN_FLIGHT"))
    s.opt.interval = 0
    s.accept([turn(19, "AFTER_RESET は誰ですか？")])
    s.tick()
    try await finish()
    precondition(s.results.last?.text == "新しい質問への回答")
    s.disconnect()
    s.clear()

    // A manual note may quote older history. Never feed it back to automatic roles.
    s.session = try Session.make(in: root)
    s.state = .review
    s.accept([turn(1, "古い議論")])
    s.toggleAI(true)
    s.accept([turn(2, "MIXED_PAYLOAD")])
    s.request(scribe: true)
    try await finish()
    precondition(s.noteText.contains("MEM_MANUAL"))
    s.accept([turn(3, "AFTER_RESET は誰ですか？")])
    s.tick()
    try await finish()
    precondition(s.results.last?.text == "新しい質問への回答")
    s.disconnect()
    s.clear()

    s.session = try Session.make(in: root)
    s.state = .review
    s.toggleAI(true)
    s.opt.interval = 30
    s.accept([turn(1, "SILENT_PAYLOAD")])
    s.tick()
    try await finish()
    let problem = turn(2, "時計の表示が固定されたまま")
    s.accept([problem])
    s.tick()
    try await finish()
    precondition(s.noteText.contains("表示が止まる"))
    s.tick()
    try await finish()
    precondition(s.results.last?.kind == "check" && !s.locked)
    s.accept([turn(3, "時計を修正")])
    s.tick()
    try await finish()
    precondition(!s.noteText.contains("表示が止まる") && s.noteText.contains("正常に復帰"))
    let md = try String(contentsOf: s.session!.md, encoding: .utf8)
    precondition(!md.contains("経過時間が不明") && md.contains("正常に復帰"))
    s.request(scribe: true)
    try await finish()
    precondition(s.latestNote?.fullOutline == true && s.latestNote?.coveredIDs?.count == 3)
    s.disconnect()
    s.clear()
    var queue = AssistQueue()
    let topic = MeetingTopic(title: "時計", point: "表示不良", issue: "停止", quote: problem.text)
    queue.update([topic], from: [turn(0, "違う発言")])
    precondition(queue.pending == 0)
    queue.update([topic,topic], from: [problem])
    precondition(queue.pending == 1 && queue.plan(in: [problem])?.issue == "停止")
    queue.update([MeetingTopic(title: "時計", point: "復帰")], from: [])
    precondition(queue.pending == 0)
    let direct = turn(5, "時計の表示が固定されたままですか？")
    queue.add([direct])
    queue.update([topic], from: [direct])
    let plan = queue.plan(in: [direct])!
    precondition(plan.issue == nil)
    queue.complete(plan, answered: true)
    precondition(queue.pending == 0)
    let archive = try Session.make(in: root)
    try append(turn(1, "はい"), archive.rejected)
    try append(turn(2, "古い記録"), archive.transcript)
    try append(Advice(at: 2, kind: "summary", text: "以前の要点"), archive.log)
    s.restore(archive.dir)
    precondition(s.rejected.count == 1 && s.turns.count == 1 && s.noteText.contains("以前の要点"))
    s.toggleAI(true)
    s.tick()
    precondition(!s.locked)
    s.disconnect()
    s.clear()
    let fragments = [turn(0,"会議全体を"), turn(1,"要約してください"), turn(2,"次の話題"), turn(7,"再開")]
    let grouped = Utterance.paragraphs(fragments)
    precondition(grouped.count == 3 && grouped.first?.text == "会議全体を要約してください。")
    precondition(fragments.first?.text == "会議全体を")
    print("PASS: paragraph boundaries, issue verification, no-update context, resolution and full refresh")

    let context = MeetingContext(brief: "受付は水曜日までです。")
    func reply(_ text: String, focus: Bool, automatic: Bool) throws -> Advice? {
      let target = turn(1, text)
      return try Advisor.ask(
        [target], snapshot: nil, scribe: false, question: automatic ? "" : "根拠を教えてください",
        prior: "", opt: s.opt, child: Child(), context: context,
        focus: focus ? target : nil, automatic: automatic)
    }
    let low = try reply("WEAK_ANSWER", focus: true, automatic: true)
    let uncertain = try reply("NO_BASIS", focus: true, automatic: true)
    let manual = try reply("NO_BASIS", focus: true, automatic: false)
    let verified = try reply("VALID_FACT", focus: false, automatic: true)
    let invalid = try reply("UNSUPPORTED", focus: false, automatic: true)
    precondition(low == nil && uncertain == nil && manual?.kind == "check")
    precondition(verified?.kind == "correction" && verified?.source == context.brief && invalid == nil)
    print("PASS: shared decisions, late audio, consent reset, manual isolation, no-change, abstention, evidence")
  }
}
