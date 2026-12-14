import Foundation

enum AssistQueueChecks {
  static func run() {
    func turn(_ n: Int, _ text: String, _ track: Track = .mic) -> Utterance {
      Utterance(at: Double(n), until: Double(n + 1), track: track, text: text)
    }
    let incidental = [
      "あのー", "はい。", "ありがとうございます！", "投影を終えようかな。", "色を変えたいかな",
      "声は聞こえていますか？", "こちらの画面が見えてますか", "聞こえてるのかな", "？？",
    ].enumerated().map { turn($0.offset, $0.element) }
    var queue = AssistQueue()
    queue.add(incidental)
    precondition(queue.pending == 0 && queue.plan(in: incidental) == nil)
    let selected = incidental[4]
    let manual = AssistQueue.nearby(selected, in: incidental)
    precondition(manual.count == 6 && manual.contains { $0.id == selected.id })

    for text in [
      "資料ではいつまでかな", "予算は足りていますか", "どうしようかな？", "案内をどこに出そうかな",
      "一般会員にも履歴は見えますか？", "費用を比較してください。", "変更点を教えてほしい", "何人？",
      "条件を確認して下さい", "期日は明日ですか。先に申請しようかな", "つながってるのかな",
    ] { precondition(AssistQueue.isQuestion(text), text) }
    let facts = [turn(10, "予算は二万円です。"), turn(11, "トレリス？"), turn(12, "映像が見えません")]
    queue.add(facts)
    let review = queue.plan(in: facts)!
    precondition(review.focus == nil && review.material.map(\.id) == facts.map(\.id))
    queue.complete(review)

    let first = turn(20, "昼食は何時ですか？")
    let repeatTurn = turn(22, "昼食は何時でしょうかね。")
    queue.add([first])
    let active = queue.plan(in: [first])!
    queue.add([repeatTurn])
    precondition(queue.pending == 1 && active.focus?.id == first.id)
    queue.complete(active)
    queue.add([turn(25, "昼食は何時かな")])
    precondition(queue.pending == 0)
    queue.add([turn(33, first.text), turn(34, first.text, .teams)])
    precondition(queue.questions.count == 2)

    queue = AssistQueue()
    let separate = [
      "単価は1.2円ですか", "単価は12円ですか", "単価は12円ではないですか", "原価は12円ですか",
      "原価は12円でしたっけ", "対象はA Bですか", "対象はABですか",
    ].enumerated().map { turn($0.offset, $0.element) }
    queue.add(separate)
    precondition(queue.questions.map(\.id) == separate.map(\.id))
    let plan = queue.plan(in: separate)!
    precondition(plan.material.count <= 6 && plan.material.first?.id == separate.first?.id)
    queue.complete(plan)
    precondition(queue.questions.first?.id == separate[1].id)

    queue = AssistQueue()
    let change = [turn(0, "いつですか？"), turn(1, "次は出荷です。"), turn(2, "いつですか？")]
    queue.add(change, includeReview: false)
    precondition(queue.pending == 2 && queue.questions.count == 2)
    let next = queue.plan(in: change)!
    precondition(next.material.map(\.id) == change.map(\.id))
    print("PASS: automatic triage, source review, question repeats and manual context")
  }
}
