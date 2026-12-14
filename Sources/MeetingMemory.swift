import Foundation

/// A bounded excerpt of accepted notes. The caller owns the consent boundary.
struct MeetingMemory {
  private struct Entry {
    let body: String
    let line: String
    let priority: Bool
  }
  private var entries = [Entry]()
  private static let header = "過去の書記の抜粋。各時点の記録であり、後の訂正・変更を優先。"
  private static let important = ["決定事項", "次のアクション", "訂正・変更"]
  private static let headings = important + ["未解決の問い", "要点", "要点・決定事項"]

  var text: String {
    guard !entries.isEmpty else { return "" }
    return ([Self.header] + entries.map(\.line)).joined(separator: "\n")
  }

  mutating func remember(_ note: Advice) {
    guard note.kind == "summary" else { return }
    if let topics = note.topics {
      for topic in topics {
        entries.removeAll { $0.body == topic.title }
        let fields: [(String, String?)] = [
          ("話題", topic.title), ("要点", topic.point), ("決定", topic.decision),
          ("次の行動", topic.action), ("未解決", topic.issue), ("詳細", topic.detail),
        ]
        let line = fields.compactMap { label, value -> String? in
          guard let value, !value.isEmpty else { return nil }
          return label + "＝" + value
        }.joined(separator: " / ")
        entries.append(Entry(body: topic.title, line: String(line.prefix(1000)),
          priority: topic.decision?.isEmpty == false || topic.action?.isEmpty == false))
      }
    } else {
      var section = ""
      for raw in note.text.components(separatedBy: .newlines) {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = body.trimmingCharacters(in: CharacterSet(charactersIn: "#*【】[] ：:　"))
        if Self.headings.contains(title) {
          section = title
          continue
        }
        if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("・") {
          body = String(body.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        // Ignore leading [mm:ss] or [h:mm:ss] when comparing repeated notes.
        var times = ""
        while body.first == "[", let end = body.firstIndex(of: "]") {
          let time = body[..<end].dropFirst()
          guard time.contains(":"), time.allSatisfy({ "0123456789:".contains($0) }) else { break }
          times += "[\(time)]"
          body = String(body[body.index(after: end)...]).trimmingCharacters(in: .whitespaces)
        }
        guard !body.isEmpty else { continue }
        if times.isEmpty { times = "[\(stamp(note.at))]" }
        let label = section.isEmpty ? "" : section + " "
        let line = times + " " + label + body
        let priority = Self.important.contains(section)
          || ["決定", "合意", "担当", "期限", "変更", "訂正", "撤回", "解決"].contains(where: body.contains)
        entries.removeAll { $0.body == body }
        entries.append(Entry(
          body: body, line: line.count <= 1000 ? line : String(line.prefix(500)) + "…"
            + String(line.suffix(499)), priority: priority))
      }
    }
    // Reserve up to 1,000 characters for milestones. Fill the rest with
    // the latest complete lines, then emit both groups in their original order.
    var remaining = 2400 - Self.header.count
    var keep = Set<Int>()
    for milestones in [true, false] {
      for i in entries.indices.reversed() where !keep.contains(i) {
        let cost = entries[i].line.count + 1
        if milestones && (!entries[i].priority || remaining - cost < 1400) { continue }
        guard cost <= remaining else { continue }
        keep.insert(i)
        remaining -= cost
      }
    }
    entries = entries.indices.filter { keep.contains($0) }.map { entries[$0] }
  }
}
