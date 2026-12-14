import Foundation

/// A question is kept independently of later turns. Ordinary turns are grouped for review.
struct AssistQueue {
  struct Plan {
    var focus: Utterance?
    var material: [Utterance]
    var ids: Set<UUID>
    var issue: String? = nil
    var title: String? = nil
  }
  private(set) var questions: [Utterance] = []
  private var other: [Utterance] = []
  // A repeat can arrive after the original was dispatched or completed.
  private var lastQuestion: (track: Track, at: Double, key: String)?
  private var issues = [(title: String, issue: String, focus: Utterance)]()
  private var handled = [String: String]()
  private var answered = Set<UUID>()
  var urgent: Int { questions.count + issues.count }
  var pending: Int { urgent + other.count }

  mutating func update(_ topics: [MeetingTopic], from turns: [Utterance], revisions: [TranscriptRevision] = []) {
    for topic in topics {
      let issue = topic.issue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if handled[topic.title] == issue { continue }
      issues.removeAll { $0.title == topic.title }
      handled[topic.title] = nil
      guard !issue.isEmpty, let quote = topic.quote, quote.count >= 3,
        let focus = turns.last(where: { $0.text.contains(quote) }),
        Self.route(focus.text) != .contextOnly
      else { continue }
      handled[topic.title] = issue
      let ids = revisions.first { $0.updated.contains { $0.id == focus.id } }?.ids ?? [focus.id]
      if answered.isDisjoint(with: ids), !questions.contains(where: { ids.contains($0.id) }) {
        issues.append((topic.title, issue, focus))
      }
    }
  }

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
    return subject.isEmpty
      || ["画面", "声", "音声", "音", "こちらの声", "こちらの画面"].contains {
        subject == $0 || subject == $0 + "は" || subject == $0 + "が"
      }
  }

  static func explicit(_ raw: String) -> Bool {
    let phrase = raw.filter { !$0.isWhitespace }.trimmingCharacters(in: punctuation)
    let requests = ["アシストして", "教えて", "調べて", "確認して", "説明して", "比較して", "検索して", "答えて", "解説して"]
    return ["アシストお願い", "アシストお願いします", "アシストをお願いします"].contains(where: phrase.hasSuffix)
      || requests.contains { verb in
        ["", "ください", "下さい", "ほしい", "欲しい", "ほしいです", "欲しいです", "もらえますか", "くれますか"].contains {
          phrase.hasSuffix(verb + $0)
        }
      }
  }

  private static func route(_ raw: String) -> Route {
    let text = raw.filter { !$0.isWhitespace }
    let phrase = text.trimmingCharacters(in: punctuation)
    if phrase.isEmpty
      || [
        "えっと", "えーと", "あの", "あのー", "うん", "うんうん", "はい", "はいはい", "なるほど",
        "そうですね", "そうですか", "了解です", "ごめん", "すみません", "ありがとうございます", "ありがとうございました",
      ].contains(phrase) || isCallCheck(phrase)
    {
      return .contextOnly
    }
    if explicit(phrase) { return .question }
    // Avoid treating personal plans as requests. Keep interrogatives and mixed
    // statements, including questions whose only marker is a tentative ending.
    let intent = ["ようかな", "ておこうかな", "たいかな", "にしようかと思います"]
    let interrogatives = ["何", "誰", "どこ", "どれ", "どの", "どう", "いつ", "なぜ", "いくら", "どっち", "いくつ"]
    if intent.contains(where: { phrase.hasSuffix($0) })
      && !interrogatives.contains(where: phrase.contains)
      && phrase.components(separatedBy: punctuation).count == 1
    {
      return .contextOnly
    }
    if text.contains("?") || text.contains("？") {
      // A lone phonetic name may be an ASR fragment. Keep it for source review.
      if phrase.allSatisfy({ $0 >= "ァ" && $0 <= "ヿ" }) { return .review }
      return .question
    }
    let endings = [
      "動かない", "動いてない", "原因がわからない", "困っています",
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
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(
      in: punctuation)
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
        if !Self.explicit(turn.text), let last = lastQuestion, last.track == turn.track,
          last.key == key,
          turn.at >= last.at, turn.at - last.at <= 12
        {
          continue
        }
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
    if let focus = questions.first(where: { Self.explicit($0.text) }) ?? questions.first {
      return Plan(focus: focus, material: Self.nearby(focus, in: turns), ids: [focus.id])
    }
    if let item = issues.first {
      return Plan(
        focus: item.focus, material: Self.nearby(item.focus, in: turns),
        ids: [item.focus.id], issue: item.issue, title: item.title)
    }
    guard !other.isEmpty else { return nil }
    let batch = Array(other.prefix(6))
    return Plan(focus: nil, material: batch, ids: Set(batch.map(\.id)))
  }
  mutating func complete(_ plan: Plan, answered didAnswer: Bool = false) {
    if didAnswer, let focus = plan.focus {
      answered.insert(focus.id)
      issues.removeAll { $0.focus.id == focus.id }
    } else if let title = plan.title {
      issues.removeAll { $0.title == title && $0.issue == plan.issue }
    }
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
  var modelKind: String?
  var confidence: String?
  var modelReason: String?
  var appReason: String?
}

extension Activity {
  var reasonLabel: String {
    switch appReason {
    case "empty_message": return "回答本文なし"
    case "quote_mismatch": return "発言の引用不一致"
    case "source_mismatch": return "資料の引用不一致"
    case "unverified_correction": return "指摘の根拠不足"
    case "review_only": return "資料照合の対象外"
    case "hypothesis": return "仮説として表示"
    case "duplicate": return "重複"
    case "web_disabled": return "Web検索オフ"
    case "web_failed": return "検索結果の確認失敗"
    case "web_blocked": return "検索語の確認失敗"
    case "accepted": return "採用"
    case "clarification": return "要確認として表示"
    case "model_none": return "AIが見送り · " + modelReasonLabel
    default: return result == "error" ? "処理失敗" : "理由の記録なし"
    }
  }
  var modelReasonLabel: String {
    switch modelReason {
    case "insufficient_context": return "情報不足"
    case "unclear_audio": return "聞き取り不明"
    case "resolved": return "解決済み"
    case "not_question": return "質問ではない"
    case "no_conflict": return "矛盾なし"
    case "needs_web": return "Web検索が必要"
    case "unverified": return "根拠不足"
    default: return "理由の指定なし"
    }
  }
}
