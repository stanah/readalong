import Foundation

struct DebugEvent: Codable, Identifiable {
  let id: UUID
  let at: Double
  let kind: String
  let x: Double?
  let y: Double?
  init(_ at: Double, _ kind: String, x: Double? = nil, y: Double? = nil) {
    id = UUID()
    self.at = max(0, at)
    self.kind = kind
    self.x = x
    self.y = y
  }
  var line: String {
    let position =
      x.flatMap { a in y.map { b in String(format: " (%.0f%%, %.0f%%)", a * 100, b * 100) } } ?? ""
    return "[\(stamp(at))] \(kind)\(position)"
  }
}

struct DebugTarget: Codable, Identifiable {
  var id: UInt32
  var pid: Int32
  var app: String
  var bundle: String
  var version: String
}

struct DebugRun: Codable {
  var id: UUID
  var target: DebugTarget
  var duration: Double
  var system = ProcessInfo.processInfo.operatingSystemVersionString
  var format = 1
  var video = "screen.mov"
  var warnings = [String]()
}

extension Session {
  static var debugRoot: URL {
    sessions.deletingLastPathComponent().appendingPathComponent("DebugSessions")
  }
  var operations: URL { dir.appendingPathComponent("events.jsonl") }
  var movie: URL { dir.appendingPathComponent("screen.mov") }
  var runInfo: URL { dir.appendingPathComponent("session.json") }

  func writeDebug<T: Encodable>(_ data: T, to path: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try put(String(decoding: try encoder.encode(data), as: UTF8.self), path)
  }
}
