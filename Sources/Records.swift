import Foundation

let fs = Foundation.FileManager()
let home = fs.homeDirectoryForCurrentUser
let sessions = home.appendingPathComponent(
  "Library/Application Support/Readalong/Sessions", isDirectory: true)
func stamp(_ t: Double) -> String {
  let x = max(0, Int(t))
  return x >= 3600
    ? String(format: "%d:%02d:%02d", x / 3600, x / 60 % 60, x % 60)
    : String(format: "%02d:%02d", x / 60, x % 60)
}
struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
func privateFolder(_ url: URL) throws {
  try fs.createDirectory(
    at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}
func put(_ text: String, _ url: URL) throws {
  try Data(text.utf8).write(to: url, options: .atomic)
  try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}
func append<T: Encodable>(_ item: T, _ url: URL) throws {
  var data = try JSONEncoder().encode(item)
  data.append(10)
  if !fs.fileExists(atPath: url.path) {
    guard fs.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
    else { throw Problem("記録ファイルを作成できません。") }
  }
  let file = try FileHandle(forWritingTo: url)
  defer { try? file.close() }
  try file.seekToEnd()
  try file.write(contentsOf: data)
}
func readRows<T: Decodable>(_ url: URL) throws -> [T] {
  if !fs.fileExists(atPath: url.path) { return [] }
  return try Data(contentsOf: url).split(separator: 10).map {
    try JSONDecoder().decode(T.self, from: Data($0))
  }
}
enum Track: String, Codable, CaseIterable {
  case teams, mic
  var name: String { self == .teams ? "Teams" : "マイク" }
}
struct Clip: Codable {
  var file: String
  var track: Track
  var start: Double
  var duration: Double
  var hz: Double
  var channels: Int
  var peak: Float
}
struct Utterance: Codable, Identifiable {
  var id = UUID()
  var at: Double
  var until: Double
  var track: Track
  var text: String
  var line: String { "[\(stamp(at))] \(track.name)　\(text)" }
}
extension Utterance {
  static func paragraphs(_ turns: [Utterance]) -> [Utterance] {
    var result = [Utterance]()
    func ending(_ text: String) -> String {
      if ["ですか","ますか","でしょうか"].contains(where: text.hasSuffix) { return "？" }
      if ["です","ます","でした","ません","ました","ください"].contains(where: text.hasSuffix) { return "。" }
      return ""
    }
    for var t in turns {
      t.text = t.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !t.text.isEmpty else { continue }
      if var last = result.last, last.track == t.track, t.at - last.until <= 3,
        last.text.count + t.text.count <= 240,
        last.text.count < 110 || (ending(last.text).isEmpty && !"。！？?!.".contains(last.text.last!))
      {
        if !["が","けど","ので","か","よ","ね","し","、","。","？","?","！","!"].contains(where: t.text.hasPrefix) {
          last.text += ending(last.text)
        }
        if let a = last.text.last, let b = t.text.first, a.isASCII, b.isASCII,
          (a.isLetter || a.isNumber || ".?!,".contains(a)), (b.isLetter || b.isNumber) { last.text += " " }
        last.text += t.text
        last.until = max(last.until, t.until)
        result[result.count - 1] = last
      } else { result.append(t) }
    }
    for i in result.indices { result[i].text += ending(result[i].text) }
    return result
  }
}

struct MeetingTopic: Codable, Identifiable {
  var title: String
  var point: String
  var detail: String?
  var decision: String?
  var action: String?
  var issue: String?
  var quote: String?
  var id: String { title }
  var details: String {
    [("詳細",detail),("決定",decision),("次の行動",action),("未解決",issue),("発言",quote)]
      .compactMap { label, value in
        guard let value, !value.isEmpty else { return nil }
        return "\(label)　\(value)"
      }.joined(separator: "\n\n")
  }
  var markdown: String {
    ["### " + title, point, details].filter { !$0.isEmpty }.joined(separator: "\n\n")
  }
}

struct MeetingOutline {
  var topics = [MeetingTopic]()
  var legacy = [String]()
  init(_ results: [Advice]) {
    for note in results where note.kind == "summary" {
      guard let changes = note.topics else {
        legacy.append("[\(stamp(note.at))] \(note.text)")
        continue
      }
      if note.fullOutline == true { topics.removeAll(); legacy.removeAll() }
      for topic in changes {
        if let i = topics.firstIndex(where: { $0.title == topic.title }) { topics[i] = topic }
        else { topics.append(topic) }
      }
    }
  }
  var text: String { (topics.map(\.markdown) + legacy).joined(separator: "\n\n") }
}

struct Advice: Codable, Identifiable {
  var id = UUID()
  var at: Double
  var kind: String
  var text: String
  var quote: String = ""
  var question: String = ""
  var location: String = ""
  var source: String = ""
  var model: String = ""
  var topics: [MeetingTopic]? = nil
  var fullOutline: Bool? = nil
  var coveredIDs: [UUID]? = nil
  var title: String {
    switch kind {
    case "correction": return "注意 · 前提や資料との相違"
    case "check": return "要確認"
    case "hypothesis": return "仮説 · 未検証"
    case "web": return "Web検索"
    case "summary": return "書記ノート"
    default: return "アシスト"
    }
  }
}
struct Session {
  let dir: URL
  var rejected: URL { dir.appendingPathComponent("filtered.jsonl") }
  var revisions: URL { dir.appendingPathComponent("revisions.jsonl") }
  var transcript: URL { dir.appendingPathComponent("transcript.jsonl") }
  var log: URL { dir.appendingPathComponent("analysis.jsonl") }
  var index: URL { dir.appendingPathComponent("tracks.jsonl") }
  var md: URL { dir.appendingPathComponent("notes.md") }
  init(dir: URL) { self.dir = dir }
  static func make(in parent: URL = sessions) throws -> Session {
    try privateFolder(parent)
    let format = DateFormatter()
    format.dateFormat = "yyyyMMdd-HHmmss"
    let folder = parent.appendingPathComponent(
      format.string(from: Date()) + "-" + UUID().uuidString.prefix(6))
    try privateFolder(folder)
    var u = folder
    var props = URLResourceValues()
    props.isExcludedFromBackup = true
    try u.setResourceValues(props)
    let s = Session(dir: folder)
    try put(
      "Readalong\n" + ISO8601DateFormatter().string(from: Date())
        + "\ntracks.jsonl · start/duration in seconds, measured from capture start (including pauses)\n",
      folder.appendingPathComponent("session.txt"))
    return s
  }
  func notes(_ turns: [Utterance], _ analysis: [Advice]) throws {
    var out = "# Readalong · \(dir.lastPathComponent)\n"
    let context = try loadContext()
    if !context.name.isEmpty { out += "\n会議名　" + context.name + "\n" }
    if !context.brief.isEmpty {
      out += "\n## 事前メモ\n\n" + context.lines.map { "> " + $0 }.joined(separator: "\n") + "\n"
    }
    if !context.folders.isEmpty {
      out += "\n## 参照フォルダの設定\n\n"
      for (i, path) in context.folders.enumerated() {
        out += "\(i + 1). \(URL(fileURLWithPath: path).lastPathComponent)\n"
      }
    }
    let outline = MeetingOutline(analysis).text
    if !outline.isEmpty { out += "\n## 書記ノート\n\n" + outline + "\n" }
    for entry in analysis where entry.kind != "summary" {
      out += "\n## \(stamp(entry.at))　\(entry.title) · \(entry.model)\n\n"
      if !entry.question.isEmpty { out += entry.question + "\n\n" }
      if !entry.quote.isEmpty { out += "> " + entry.quote + "\n\n" }
      out += entry.text + "\n"
      if !entry.location.isEmpty { out += "\n" + entry.location + "\n\n    " + entry.source + "\n" }
    }
    out += "\n## 文字起こし\n\n"
    for t in Utterance.paragraphs(turns) { out += "- " + t.line + "\n" }
    try put(out, md)
  }
}
struct Options {
  var whisper = "/opt/homebrew/bin/whisper-cli"
  var model = home.appendingPathComponent(
    "Library/Application Support/Amical/models/ggml-large-v3-turbo.bin"
  ).path
  var claude = home.appendingPathComponent(".local/bin/claude").path
  var scribe = "haiku"
  var assist = "sonnet"
  var language = "ja"
  var japaneseOnly: Bool {
    URL(fileURLWithPath: model).lastPathComponent.lowercased().contains("kotoba-whisper")
  }
  mutating func selectSpeechModel(_ url: URL) {
    model = url.standardizedFileURL.path
    if japaneseOnly { language = "ja" }
  }
  var microphone = true
  var teams = true
  var hasInput: Bool { teams || microphone }
  var inputName: String {
    if teams { return microphone ? "Teams ＋ マイク" : "Teams のみ" }
    return microphone ? "マイクのみ" : "入力未選択"
  }
  var inputNotice: String {
    switch (teams, microphone) {
    case (true, true): return "Teams の通話音声・通知音とマイクを別々に記録します。Teams でミュート中もマイクを記録します。"
    case (true, false): return "Teams の通話音声と通知音を記録します。マイクは使用しません。"
    case (false, true): return "Mac の既定のマイクだけを記録します。Teams を開く必要はありません。"
    case (false, false): return "記録する音声を選んでください。"
    }
  }
  func includes(_ track: Track) -> Bool { track == .mic ? microphone : teams }
  var tokenLimit = 0
  var webSearch = false
  var interval = 30
  var vocabulary = ""
  var cpu = false
  var speechTitle: String {
    guard fs.isReadableFile(atPath: model) else { return "モデル未選択" }
    return SpeechModel.entry(model)?.name ?? URL(fileURLWithPath: model).lastPathComponent
  }
  var audioValid: Bool {
    fs.isExecutableFile(atPath: whisper) && fs.isReadableFile(atPath: model)
      && model.lowercased().hasSuffix(".bin")
  }
  mutating func setWebSearch(_ allowed: Bool, defaults: UserDefaults = .standard) {
    webSearch = allowed
    defaults.set(allowed, forKey: "assistWebSearch")
  }
  static func read(from d: UserDefaults = .standard) -> Options {
    var o = Options()
    o.model = d.string(forKey: "model") ?? o.model
    if !fs.isReadableFile(atPath: o.model), let spec = SpeechModel.entry(o.model),
      let replacement = ModelLibrary().locate(
        spec, selected: o.model, other: d.stringArray(forKey: "speechModelPaths") ?? [])
    {
      o.selectSpeechModel(replacement)
    }
    o.scribe = d.string(forKey: "scribe") ?? o.scribe
    o.assist = d.string(forKey: "assist") ?? o.assist
    o.claude = d.string(forKey: "claude") ?? o.claude
    o.language = o.japaneseOnly ? "ja" : (d.string(forKey: "language") ?? o.language)
    o.tokenLimit = max(0, d.integer(forKey: "tokenLimit"))
    o.webSearch = d.bool(forKey: "assistWebSearch")
    let previous = (d.object(forKey: "interval") as? Int) ?? 90
    let interval = (d.object(forKey: "intervalV3") as? Int) ?? (previous == 90 ? 30 : previous)
    o.interval = interval == 0 ? 0 : min(300, max(15, interval))
    o.vocabulary = d.string(forKey: "vocabulary") ?? ""
    o.teams = (d.object(forKey: "teams") as? Bool) ?? true
    o.microphone = (d.object(forKey: "mic") as? Bool) ?? true
    o.cpu = d.bool(forKey: "cpu")
    return o
  }
  func save() {
    let d = UserDefaults.standard
    for (k, v) in [
      "model": model, "scribe": scribe, "assist": assist, "language": language,
      "claude": claude,
    ] { d.set(v, forKey: k) }
    d.set(tokenLimit, forKey: "tokenLimit")
    d.set(webSearch, forKey: "assistWebSearch")
    d.set(interval, forKey: "intervalV3")
    d.set(vocabulary, forKey: "vocabulary")
    d.set(teams, forKey: "teams")
    d.set(microphone, forKey: "mic")
    d.set(cpu, forKey: "cpu")
  }
}
final class Child: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Process?
  private var cancelled = false
  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }
  func cancel() {
    lock.lock()
    defer { lock.unlock() }
    cancelled = true
    if let p = current, p.isRunning { p.terminate() }
  }
  func run(
    _ program: String, _ arguments: [String], cwd: URL, stdin: String = "", seconds: Double = 120,
    local: Bool = false
  ) throws -> Data {
    let out = fs.temporaryDirectory.appendingPathComponent("Readalong-" + UUID().uuidString)
    try privateFolder(out)
    defer { try? fs.removeItem(at: out) }
    let input = out.appendingPathComponent("input")
    let output = out.appendingPathComponent("output")
    try put(stdin, input)
    try put("", output)
    let from = try FileHandle(forReadingFrom: input)
    let to = try FileHandle(forWritingTo: output)
    defer {
      try? from.close()
      try? to.close()
    }
    let p = Process()
    let done = DispatchSemaphore(value: 0)
    p.executableURL = URL(fileURLWithPath: program)
    p.arguments = arguments
    p.currentDirectoryURL = cwd
    p.standardOutput = to
    p.standardInput = from
    p.standardError = FileHandle.nullDevice
    var env = local ? [:] : ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["HOME"] = home.path
    env["TMPDIR"] = out.path
    env["LANG"] = "en_US.UTF-8"
    env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
    env["CLAUDE_CODE_SKIP_PROMPT_HISTORY"] = "1"
    p.environment = env
    p.terminationHandler = { _ in done.signal() }
    lock.lock()
    if cancelled {
      lock.unlock()
      throw CancellationError()
    }
    do {
      try p.run()
      current = p
      lock.unlock()
    } catch {
      lock.unlock()
      throw error
    }
    defer {
      lock.lock()
      current = nil
      lock.unlock()
    }
    if done.wait(timeout: .now() + seconds) == .timedOut {
      if p.isRunning { p.terminate() }
      if done.wait(timeout: .now() + 2) == .timedOut, p.isRunning {
        kill(p.processIdentifier, SIGKILL)
      }
      throw Problem("処理がタイムアウトしました。")
    }
    guard p.terminationStatus == 0 else {
      throw Problem(
        "\(URL(fileURLWithPath:program).lastPathComponent) が終了コード \(p.terminationStatus) を返しました。")
    }
    guard (try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 8_000_000 else {
      throw Problem("出力が大きすぎます。")
    }
    return try Data(contentsOf: output)
  }
}

// Keep the original transcript immutable, including the IDs used by live assistance.
struct TranscriptRevision: Codable {
  let ids: [UUID]
  let updated: [Utterance]

  init?(_ original: [Utterance], _ candidate: [Utterance]) {
    func clean(_ text: String) -> String {
      text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    let before = original.map { clean($0.text) }
    let old = before.joined()
    let new = candidate.map { clean($0.text) }.joined()
    guard let first = original.first, !old.isEmpty, !new.isEmpty,
      candidate.allSatisfy({ $0.track == first.track }),
      new.count * 4 >= old.count * 3, new.count <= old.count * 2,
      old.filter({ $0.isNumber }) == new.filter({ $0.isNumber })
    else { return nil }
    // Align the entire window so recovered words between two clips do not
    // displace the next match. Protect short answers and explicit negation.
    guard old.count <= 1000 else { return nil }
    for term in ["ない", "ません", "違う", "いいえ"] {
      guard old.components(separatedBy: term).count == new.components(separatedBy: term).count
      else { return nil }
    }
    let removed = Set(Array(new).difference(from: Array(old)).removals.compactMap { change -> Int? in
      if case .remove(let offset, _, _) = change { return offset }
      return nil
    })
    var offset = 0
    for word in before {
      let range = offset..<(offset + word.count)
      offset = range.upperBound
      if ["えっと", "えーと", "あのー"].contains(word) { continue }
      let lost = range.filter(removed.contains).count
      if lost == 0 || (word.count >= 3 && lost * 2 <= word.count) { continue }
      // A short misheard fragment may be replaced between two intact phrases.
      // Never accept a deletion or infer a different yes/no response here.
      guard word.count <= 2, !["はい","うん","いや","違う","不要","必要","拒否","同意"].contains(word),
        removed.count * 10 <= old.count, range.lowerBound >= 4, old.count - offset >= 4
      else { return nil }
      let left = old.prefix(range.lowerBound).suffix(4)
      let right = old.dropFirst(offset).prefix(4)
      guard let start = new.range(of: left)?.upperBound,
        let end = new[start...].range(of: right)?.lowerBound,
        (1...8).contains(new.distance(from: start, to: end))
      else { return nil }
    }
    ids = original.map(\.id)
    updated = candidate
  }

  static func apply(_ revisions: [Self], to turns: [Utterance]) -> [Utterance] {
    guard !revisions.isEmpty else { return turns }
    var available = Set(turns.map(\.id))
    var additions = [Utterance]()
    for revision in revisions where !revision.updated.isEmpty && revision.ids.allSatisfy(available.contains) {
      available.subtract(revision.ids)
      additions += revision.updated
    }
    return (turns.filter { available.contains($0.id) } + additions).sorted { $0.at < $1.at }
  }
}
