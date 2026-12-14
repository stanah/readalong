import Foundation

enum ContextChecks {
  static func run(in root: URL) throws {
    let session = try Session.make(in: root)
    let legacy = try session.loadContext()
    precondition(legacy == MeetingContext())
    let claim = "受付は金曜日に終了します。"
    let actual = "受付の締め切りは木曜日です。"
    let turns = [Utterance(at: 18, until: 21, track: .teams, text: claim)]
    let text = MeetingContext(title: "春の展示会", brief: "出展者の募集日程\n" + actual)
    var full = text
    full.folders = ["日程", "会場"].map {
      root.appendingPathComponent("private-parent-712").appendingPathComponent($0).path
    }
    try session.saveContext(full)
    let restored = try Session(dir: session.dir).loadContext()
    precondition(restored == full)
    try session.saveContext(text)
    let updated = try session.loadContext()
    precondition(updated == text)
    print("PASS: legacy record, meeting context round trip, cleared folder selections")

    func check(_ line: Int, _ excerpt: String, in context: MeetingContext) -> Advice? {
      Review(
        kind: "correction", quote: claim, message: "締め切りを確認してください。", file: "@context",
        line: line, excerpt: excerpt, confidence: "high"
      ).validate(
        snapshot: nil, turns: turns, question: "", model: "sonnet", now: 22, context: context)
    }
    let valid = check(2, actual, in: text)
    precondition(valid?.kind == "correction" && valid?.source == actual)
    precondition(check(1, actual, in: text)?.kind == "check")
    precondition(check(2, "受付の締め切りは金曜日です。", in: text)?.kind == "check")
    precondition(check(2, actual, in: legacy)?.kind == "check")
    precondition(check(0, actual, in: full)?.kind == "check")
    print("PASS: text-only references require matching brief line and excerpt")

    let copy = root.appendingPathComponent("private-copy-395")
    try privateFolder(copy)
    try put("資料の抜粋", copy.appendingPathComponent("schedule.md"))
    let snapshot = Snapshot(root: copy, files: ["schedule.md"], revision: "")
    let mock = root.appendingPathComponent("context-mock")
    try put(
      """
      #!/bin/sh
      input=$(cat)
      case "$input" in *'春の展示会'*) ;; *) exit 20 ;; esac
      case "$input" in *'\(actual)'*) ;; *) exit 21 ;; esac
      case "$input" in *'private-parent-712'*|*'private-copy-395'*) exit 22 ;; esac
      case "$*" in
        *'--model haiku'*)
          test ! -f schedule.md || exit 23
          case "$*" in *'Read,Grep,Glob'*) exit 24 ;; esac
          echo '{"topics": [{"title": "議題4", "point": "日程の確認"}]}'
          ;;
        *'--model sonnet'*)
          case "$input" in
            *'WITH_FOLDERS'*)
              test -f schedule.md || exit 25
              case "$*" in *'Read,Grep,Glob'*) ;; *) exit 26 ;; esac
              ;;
            *)
              test ! -f schedule.md || exit 27
              case "$*" in *'Read,Grep,Glob'*) exit 28 ;; esac
              ;;
          esac
          echo '{"kind":"correction","quote":"\(claim)","message":"日程を確認","file":"@context","line":2,"excerpt":"\(actual)","confidence":"high"}'
          ;;
        *) exit 29 ;;
      esac
      """, mock)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: mock.path)
    var options = Options()
    options.claude = mock.path
    for context in [text, full] {
      let attached = !context.folders.isEmpty
      for scribe in [true, false] {
        let result = try Advisor.ask(
          turns, snapshot: attached ? snapshot : nil, scribe: scribe,
          question: attached && !scribe ? "WITH_FOLDERS" : "", prior: "",
          opt: options, child: Child(), context: context)
        precondition(result.advice?.kind == (scribe ? "summary" : "correction"))
      }
    }
    print("PASS: both roles receive context, only assistant gets selected files, no host paths")
  }
}
