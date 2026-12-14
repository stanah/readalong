import Foundation

enum MeetingMemoryChecks {
  static func run() {
    var memory = MeetingMemory()
    memory.remember(Advice(at: 1, kind: "answer", text: "アシストの回答"))
    memory.remember(Advice(at: 2, kind: "summary", text: "  \n## 要点"))
    precondition(memory.text.isEmpty)
    memory.remember(Advice(at: 60, kind: "summary", text: """
      ## 決定事項
      - [00:12] 展示は土曜に開催。
      【次のアクション】
      ・佐藤さんが会場を予約する。
      未解決の問い
      [00:35] 予算はいくらか。
      """))
    precondition(memory.text.contains("[00:12] 決定事項 展示は土曜に開催。"))
    precondition(memory.text.contains("[01:00] 次のアクション 佐藤さんが会場を予約する。"))
    precondition(memory.text.contains("未解決の問い 予算はいくらか。"))
    for i in 1...40 {
      memory.remember(Advice(
        at: Double(60 + 30 * i), kind: "summary",
        text: "要点\n第\(i)回の説明 " + String(repeating: "資料", count: 60)))
      precondition(memory.text.count <= 2400)
    }
    memory.remember(Advice(at: 3700, kind: "summary", text: """
      訂正・変更
      [1:01:35] 開催は日曜に延期。
      要点
      - [1:01:36] 案内を準備中。
      * [1:01:37] 案内を準備中。
      """))
    let lines = memory.text.components(separatedBy: "\n")
    precondition(lines.contains { $0.contains("会場を予約") })
    precondition(lines.contains { $0.contains("第40回の説明") })
    precondition(!memory.text.contains("第1回の説明"))
    precondition(lines.filter { $0.contains("案内を準備中") }.count == 1)
    precondition(lines.last == "[1:01:37] 要点 案内を準備中。")
    let decision = lines.firstIndex { $0.contains("展示は土曜") }!
    let change = lines.firstIndex { $0.contains("訂正・変更 開催は日曜") }!
    precondition(decision < change)
    memory.remember(Advice(
      at: 3800, kind: "summary", text: String(repeating: "長い項目", count: 800) + "は保留。"))
    precondition(memory.text.count <= 2400 && memory.text.hasSuffix("は保留。"))
    precondition(memory.text.contains("開催は日曜"))
    precondition(MeetingMemory().text.isEmpty)
    print("PASS: bounded summary history, older decisions and actions, corrections and repetition")
  }
}
