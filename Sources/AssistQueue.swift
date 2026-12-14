import Foundation

/// A question is kept independently of later turns. Ordinary turns are grouped for review.
struct AssistQueue {
  struct Plan {
    var focus: Utterance?
    var material: [Utterance]
    var ids: Set<UUID>
  }
  private(set) var questions: [Utterance] = []
  private var other: [Utterance] = []
  // A repeat can arrive after the original was dispatched or completed.
  private var lastQuestion: (track: Track, at: Double, key: String)?
  var pending: Int { questions.count + other.count }

  private enum Route { case question, review, contextOnly }
  private static let punctuation = CharacterSet(charactersIn: "。！!…、,，.？?")

  static func isQuestion(_ raw: String) -> Bool {
    route(raw) == .question
  }

  // These turns remain in the transcript, nearby context and manual selection.
  // Match whole phrases so a question about e.g. file visibility still gets through.
  private static func isCallCheck(_ text: String) -> Bool {
    let endings = ["ますか", "ますかね", "ますでしょうか", "るかな", "るのかな", "る", "るか"]
    guard let ending = endings.first(where: { text.hasSuffix($0) }) else { return false }
    let stem = String(text.dropLast(ending.count))
    let verbs = ["見え", "見えて", "見えてい", "見れて", "見れてい", "聞こえ", "聞こえて", "聞こえてい", "映って", "映ってい"]
    guard let verb = verbs.first(where: { stem.hasSuffix($0) }) else { return false }
    let subject = String(stem.dropLast(verb.count))
    return subject.isEmpty || ["画面", "声", "音声", "音", "こちらの声", "こちらの画面"].contains {
      subject == $0 || subject == $0 + "は" || subject == $0 + "が"
    }
  }

  private static func route(_ raw: String) -> Route {
    let text = raw.filter { !$0.isWhitespace }
    let phrase = text.trimmingCharacters(in: punctuation)
    if phrase.isEmpty || [
      "えっと", "えーと", "あの", "あのー", "うん", "うんうん", "はい", "はいはい", "なるほど",
      "そうですね", "そうですか", "了解です", "ごめん", "すみません", "ありがとうございます", "ありがとうございました",
    ].contains(phrase) || isCallCheck(phrase) { return .contextOnly }
    let requests = ["教えて", "調べて", "確認して", "説明して", "比較して"]
    if requests.contains(where: { verb in
      ["", "ください", "下さい", "ほしい"].contains { phrase.hasSuffix(verb + $0) }
    }) { return .question }
    // Avoid treating personal plans as requests. Keep interrogatives and mixed
    // statements, including questions whose only marker is a tentative ending.
    let intent = ["ようかな", "ておこうかな", "たいかな", "にしようかと思います"]
    let interrogatives = ["何", "誰", "どこ", "どれ", "どの", "どう", "いつ", "なぜ", "いくら", "どっち", "いくつ"]
    if intent.contains(where: { phrase.hasSuffix($0) })
      && !interrogatives.contains(where: phrase.contains)
      && phrase.components(separatedBy: punctuation).count == 1
    { return .contextOnly }
    if text.contains("?") || text.contains("？") {
      // A lone phonetic name may be an ASR fragment. Keep it for source review.
      if phrase.allSatisfy({ $0 >= "ァ" && $0 <= "ヿ" }) { return .review }
      return .question
    }
    let endings = [
      "ですか", "ですかね", "ですかねえ", "ますか", "ますかね", "ましたか",
      "でしょうか", "でしょうかね", "だろう", "だろうか", "かな", "かなあ", "かなぁ", "のか",
      "のかね", "なの", "だっけ", "でしたっけ", "ますでしょうか", "んですかねぇ",
    ]
    let question = text.components(separatedBy: CharacterSet(charactersIn: "。！!…、,，.「」"))
      .contains { s in
        guard !s.isEmpty else { return false }
        return endings.contains(where: { s.hasSuffix($0) })
          || [
            "どういうトリガー", "どうすれば", "どうしたら", "どうやって", "どうなってる",
            "どうなっている", "何が原因", "どこを見れば", "なぜだろ", "わからないので調べ",
          ].contains(where: s.contains)
      }
    return question ? .question : .review
  }

  // Only vary sentence-final politeness. Preserve negation, numbers, symbols,
  // and word boundaries (e.g. "1.2" vs "12" or "A B" vs "AB").
  private static func questionKey(_ raw: String) -> String {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: punctuation)
    let endings = ["でしょうかね", "でしょうか", "ですかね", "ですか", "なのかな", "のかな", "かな"]
    guard let ending = endings.first(where: { text.hasSuffix($0) && text.count > $0.count })
    else { return text }
    return String(text.dropLast(ending.count))
  }
  mutating func add(_ turns: [Utterance], includeReview: Bool = true) {
    for turn in turns {
      switch Self.route(turn.text) {
      case .contextOnly: continue
      case .question:
        let key = Self.questionKey(turn.text)
        if let last = lastQuestion, last.track == turn.track, last.key == key,
          turn.at >= last.at, turn.at - last.at <= 12 { continue }
        lastQuestion = (turn.track, turn.at, key)
        questions.append(turn)
      case .review:
        lastQuestion = nil
        if includeReview { other.append(turn) }
      }
    }
  }
  static func nearby(_ turn: Utterance, in turns: [Utterance]) -> [Utterance] {
    guard let i = turns.firstIndex(where: { $0.id == turn.id }) else { return [turn] }
    let end = min(turns.count, max(6, i + 3))
    return Array(turns[max(0, end - 6)..<end])
  }
  func plan(in turns: [Utterance]) -> Plan? {
    if let focus = questions.first {
      return Plan(focus: focus, material: Self.nearby(focus, in: turns), ids: [focus.id])
    }
    guard !other.isEmpty else { return nil }
    let batch = Array(other.prefix(6))
    return Plan(focus: nil, material: batch, ids: Set(batch.map(\.id)))
  }
  mutating func complete(_ plan: Plan) {
    questions.removeAll { plan.ids.contains($0.id) }
    other.removeAll { plan.ids.contains($0.id) }
  }
}

/// Only local status codes and durations. No dialogue, prompts, file paths or CLI output.
struct Activity: Codable {
  var date = Date().timeIntervalSince1970
  let stage: String
  let result: String
  var at: Double?
  var seconds: Double?
  var count: Int?
  var backend: String?
  var filtered: Int?
  var track: String?
  var duration: Double?
  var queue: Int?
}
