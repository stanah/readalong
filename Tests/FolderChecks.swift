import Foundation

enum FolderChecks {
  static func run(in root: URL) throws {
    let plain = root.appendingPathComponent("fixtures/A/資料")
    let repo = root.appendingPathComponent("fixtures/B")
    let docs = repo.appendingPathComponent("資料")
    try privateFolder(plain)
    try privateFolder(docs)
    try put("日程案\r\n公開予定日は火曜日です。\r\n", plain.appendingPathComponent("schedule.md"))
    try put("公開予定日は水曜日です。", docs.appendingPathComponent("schedule.md"))
    try put("const units = 500", repo.appendingPathComponent("index.ts"))
    // Only a throwaway fixture is initialized. No application repository is modified.
    func git(_ args: [String]) throws {
      _ = try Child().run("/usr/bin/git", [
        "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
        "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
        "-c", "commit.gpgSign=false",
      ] + args, cwd: repo, local: true)
    }
    try git(["init", "--quiet", "--template="])
    try git(["add", "-f", "index.ts", "資料/schedule.md"])
    try git(["commit", "-qm", "fixture"])
    try put("公開予定日は木曜日です。", docs.appendingPathComponent("schedule.md"))
    try put("excluded", docs.appendingPathComponent("untracked.md"))
    for path in [
      ".hidden.txt", ".private/text.md", "node_modules/example.js", "secrets.csv",
      "credentials.txt", "build/code.swift", "recordings/tracks.jsonl", "recordings/session.txt",
      "recordings/notes.md", "binary.caf",
    ] {
      let target = plain.appendingPathComponent(path)
      try privateFolder(target.deletingLastPathComponent())
      try put("excluded", target)
    }
    try put("\0binary", plain.appendingPathComponent("binary.md"))
    try put(String(repeating: "x", count: 1_500_000), plain.appendingPathComponent("huge.txt"))
    try privateFolder(plain.appendingPathComponent("nested/.git"))
    try put("excluded", plain.appendingPathComponent("nested/readme.md"))
    try privateFolder(plain.appendingPathComponent(".private/docs"))
    try put("excluded", plain.appendingPathComponent(".private/docs/readme.md"))
    try fs.createSymbolicLink(
      at: plain.appendingPathComponent("alias.md"), withDestinationURL: docs.appendingPathComponent("schedule.md"))
    try fs.createSymbolicLink(at: plain.appendingPathComponent("linked"), withDestinationURL: docs)
    let result = try Snapshot.prepare([plain.path, docs.path, plain.path], child: Child())
    defer { try? fs.removeItem(at: result.root) }
    let first = "01-資料/schedule.md"
    let second = "02-資料/schedule.md"
    precondition(result.files == [first, second], "unexpected files: \(result.files)")
    precondition(!result.guide.contains(root.path) && result.guide.contains("02-資料/"))
    precondition(result.location(file: first, line: 2) == first + ":2")
    precondition(result.location(file: second, line: 1).hasPrefix(second + ":1 · "))
    try put("変更後の情報です。", plain.appendingPathComponent("schedule.md"))
    precondition(result.evidence(file: first, line: 2, excerpt: "公開予定日は火曜日です。") != nil)
    precondition(result.evidence(file: second, line: 1, excerpt: "公開予定日は火曜日です。") == nil)
    precondition(result.evidence(file: second, line: 1, excerpt: "公開予定日は木曜日です。") != nil)
    precondition(result.evidence(file: "../資料/schedule.md", line: 1, excerpt: "公開予定日は木曜日です。") == nil)
    let main = try Snapshot.prepare([repo.path], child: Child())
    defer { try? fs.removeItem(at: main.root) }
    precondition(main.files == ["01-B/index.ts", "01-B/資料/schedule.md"] && !main.revision.isEmpty)
    for invalid in [[], ["/"], [home.path], [plain.appendingPathComponent("linked").path],
                    [plain.appendingPathComponent("recordings").path],
                    [plain.appendingPathComponent(".private/docs").path], [plain.path, "/"]] {
      do {
        let unexpected = try Snapshot.prepare(invalid, child: Child())
        try? fs.removeItem(at: unexpected.root)
        preconditionFailure("unsafe root accepted")
      } catch is Problem {}
    }
    print("PASS: multiple folders, Git subtree, aliases, read-only copies, CRLF, exclusions")
  }
}
