import Foundation

struct MeetingContext: Codable, Equatable {
  var title = ""
  var brief = ""
  var folders = [String]()

  var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
  var isEmpty: Bool {
    name.isEmpty && brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && folders.isEmpty
  }
  var summary: String {
    var parts = [String]()
    if !brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("事前メモあり") }
    if !folders.isEmpty { parts.append("参照フォルダ \(folders.count) 件") }
    return parts.isEmpty ? (name.isEmpty ? "会話のみ" : "会議名のみ") : parts.joined(separator: "  ·  ")
  }
  var issue: String? {
    if title.count > 160 { return "会議名は160文字以内にしてください。" }
    if brief.count > 12000 { return "事前メモは12,000文字以内にしてください。" }
    return nil
  }
  mutating func add(_ urls: [URL]) {
    for url in urls {
      let path = url.standardizedFileURL.path
      if !folders.contains(path) { folders.append(path) }
    }
  }
  // Do not send paths or template storage metadata. Line indices count blank lines.
  var lines: [String] {
    brief.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
  }
  func evidence(line: Int, excerpt: String) -> String? {
    let rows = lines
    guard line > 0, line <= rows.count else { return nil }
    let original = rows[line - 1].trimmingCharacters(in: .whitespacesAndNewlines)
    guard original.count >= 5, original == excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
    else { return nil }
    return original
  }
}

extension Session {
  private var contextURL: URL { dir.appendingPathComponent("context.json") }
  func saveContext(_ context: MeetingContext) throws {
    try put(String(decoding: try JSONEncoder().encode(context), as: UTF8.self), contextURL)
  }
  func loadContext() throws -> MeetingContext {
    guard fs.fileExists(atPath: contextURL.path) else { return MeetingContext() }
    return try JSONDecoder().decode(MeetingContext.self, from: Data(contentsOf: contextURL))
  }
}

// Saved presets are opt-in. A new recording never inherits another meeting's sources.
struct ContextPresets {
  let file: URL
  init(in folder: URL = sessions.deletingLastPathComponent()) {
    file = folder.appendingPathComponent("contexts.json")
  }
  func all() throws -> [MeetingContext] {
    guard fs.fileExists(atPath: file.path) else { return [] }
    return try JSONDecoder().decode([MeetingContext].self, from: Data(contentsOf: file))
  }
  func store(_ item: MeetingContext) throws -> [MeetingContext] {
    guard !item.name.isEmpty else { throw Problem("保存する会議名を入力してください。") }
    if let issue = item.issue { throw Problem(issue) }
    return try write([item] + all().filter { $0.name != item.name })
  }
  func remove(_ name: String) throws -> [MeetingContext] {
    try write(all().filter { $0.name != name })
  }
  private func write(_ items: [MeetingContext]) throws -> [MeetingContext] {
    try privateFolder(file.deletingLastPathComponent())
    try put(String(decoding: try JSONEncoder().encode(items), as: UTF8.self), file)
    return items
  }
}
