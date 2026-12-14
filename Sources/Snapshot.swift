import Foundation

/// A short-lived collection of read-only working copies. Only the aliases and
/// paths relative to these aliases are used in prompts and evidence labels.
struct Snapshot {
  var root: URL
  var files: Set<String>
  var revision: String
  var guide = ""
  private(set) var revisions: [String: String] = [:]

  private static let allowed: Set<String> = [
    "md", "mdx", "markdown", "txt", "rst", "adoc", "asciidoc", "org", "csv", "tsv",
    "rs", "ts", "tsx", "go", "js", "jsx", "mjs", "cjs", "py", "swift", "sol", "cpp",
    "cc", "h", "hpp", "c", "java", "kt", "cs", "rb", "scala", "vue", "svelte", "zig",
    "ex", "exs", "move", "sql", "graphql", "proto", "html", "css", "php", "dart", "lua",
  ]
  private static let excluded: Set<String> = [
    "node_modules", "target", "build", "dist", "out", "deriveddata", "vendor", "coverage",
    "pods", "__pycache__", "venv", "credentials", "secrets", "private_keys",
  ]
  private static let sensitiveNames = [
    "password", "credential", "secret", "private_key", "private-key", "apikey", "api_key",
    "api-key", "access_token", "access-token", "id_rsa", "id_ed25519", "パスワード", "秘密鍵",
  ]
  private static func safe(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && !excluded.contains(name.lowercased())
      && !name.contains(where: { $0.isNewline || $0 == "\t" })
  }

  private static func gitTree(_ directory: URL) -> Bool {
    var parent = directory
    while parent.path != "/" {
      if fs.fileExists(atPath: parent.appendingPathComponent(".git").path) { return true }
      parent.deleteLastPathComponent()
    }
    return false
  }

  /// Never fall back to copying untracked files if Git fails.
  private static func trackedFiles(in directory: URL, child: Child) throws -> (String, [String]) {
    func git(_ args: [String]) throws -> Data {
      try child.run(
        "/usr/bin/git",
        ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]
          + args, cwd: directory, seconds: 25, local: true)
    }
    let names = try git(["ls-files", "--cached", "-z", "--", "."])
    let sha = (try? git(["rev-parse", "--short=10", "HEAD"])).map {
      String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    } ?? ""
    return (sha, names.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) })
  }

  private static let archive = sessions.resolvingSymlinksInPath().path.lowercased()
  private static func recordingFolder(_ dir: URL) -> Bool {
    let path = dir.path.lowercased()
    return path == archive || path.hasPrefix(archive + "/")
      || (fs.fileExists(atPath: dir.appendingPathComponent("tracks.jsonl").path)
        && fs.fileExists(atPath: dir.appendingPathComponent("session.txt").path))
  }

  /// A nested repository is an independent scope and must be added explicitly.
  private static func walk(_ directory: URL, visit: (String) throws -> Void) throws {
    var pending = [(directory, "")]
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
    while let (folder, prefix) = pending.popLast() {
      guard folder.resolvingSymlinksInPath().path == folder.path else { continue }
      for item in try fs.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
      {
        let name = item.lastPathComponent
        guard safe(name), let info = try? item.resourceValues(forKeys: keys),
          info.isSymbolicLink == false
        else { continue }
        if info.isDirectory == true {
          guard info.isPackage != true, !name.hasPrefix("Readalong-Source-"),
            !fs.fileExists(atPath: item.appendingPathComponent(".git").path), !recordingFolder(item)
          else { continue }
          pending.append((item, prefix + name + "/"))
        } else {
          try visit(prefix + name)
        }
      }
    }
  }

  static func prepare(_ paths: [String], child: Child) throws -> Snapshot {
    guard !paths.isEmpty else { throw Problem("参照するフォルダを選んでください。") }
    let root = fs.temporaryDirectory.appendingPathComponent("Readalong-Source-" + UUID().uuidString)
    try privateFolder(root)
    var snapshot = Snapshot(root: root, files: [], revision: "")
    var guides = [String]()
    var selected = Set<String>()
    var bytes = 0
    do {
      for path in paths {
        let original = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        let directory = original.resolvingSymlinksInPath()
        let name = directory.lastPathComponent
        guard path.hasPrefix("/"), directory.path != "/", directory.path != home.path,
          !home.path.hasPrefix(directory.path + "/"),
          directory.path.split(separator: "/").allSatisfy({ safe(String($0)) }),
          !name.hasPrefix("Readalong-Source-"), !recordingFolder(directory),
          let info = try? original.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey]),
          info.isDirectory == true, info.isSymbolicLink == false, info.isHidden != true
        else { throw Problem("「\(name)」は参照できません。資料のあるフォルダを選び直してください。") }
        guard selected.insert(directory.path).inserted else { continue }
        var label = String(name.prefix(60))
        while label.utf8.count > 240 { label.removeLast() }
        let alias = String(format: "%02d-", selected.count) + label
        let count = snapshot.files.count
        func copy(_ rel: String) throws {
          let key = alias + "/" + rel
          guard !rel.hasPrefix("/"), rel.split(separator: "/").allSatisfy({ safe(String($0)) }),
            !snapshot.files.contains(key)
          else { return }
          let file = directory.appendingPathComponent(rel)
          let filename = file.lastPathComponent.lowercased()
          guard allowed.contains(file.pathExtension.lowercased()),
            !sensitiveNames.contains(where: { filename.contains($0) }),
            file.path.hasPrefix(directory.path + "/"), file.resolvingSymlinksInPath().path == file.path,
            let attr = try? file.resourceValues(forKeys: [
              .isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey, .isHiddenKey,
            ]),
            attr.isRegularFile == true, attr.isSymbolicLink == false, attr.isHidden != true,
            let size = attr.fileSize, size > 0, size < 1_500_000,
            let data = try? Data(contentsOf: file), data.count == size, !data.contains(0),
            let text = String(data: data, encoding: .utf8),
            !(text.contains("-----BEGIN ") && text.contains("PRIVATE KEY-----"))
          else { return }
          bytes += data.count
          guard bytes <= 150_000_000 else {
            throw Problem("資料の合計が 150 MB を超えました。対象を絞ってください。")
          }
          let target = root.appendingPathComponent(key)
          try privateFolder(target.deletingLastPathComponent())
          try data.write(to: target, options: .withoutOverwriting)
          try fs.setAttributes([.posixPermissions: 0o400], ofItemAtPath: target.path)
          snapshot.files.insert(key)
        }

        let tracked = gitTree(directory)
        var sha = ""
        if tracked {
          let names: [String]
          do { (sha, names) = try trackedFiles(in: directory, child: child) }
          catch { throw Problem("「\(name)」の Git 管理ファイルを取得できませんでした。\(error.localizedDescription)") }
          for rel in names { try copy(rel) }
        } else {
          try walk(directory, visit: copy)
        }
        let added = snapshot.files.count - count
        guard added > 0 else {
          throw Problem("「\(name)」に参照できる\(tracked ? "Git 追跡済みの" : "")テキスト資料やソースがありません。対象を変更するか、一覧から外してください。")
        }
        snapshot.revisions[alias] = sha
        let suffix = tracked ? " · Git 作業ツリー" + (sha.isEmpty ? "" : " (HEAD \(sha))") : ""
        guides.append("\(alias)/　\(added) 件\(suffix)")
      }
      snapshot.guide = guides.joined(separator: "\n")
      if selected.count == 1 { snapshot.revision = snapshot.revisions.values.first ?? "" }
      return snapshot
    } catch {
      try? fs.removeItem(at: root)
      throw error
    }
  }

  func location(file: String, line: Int) -> String {
    let alias = file.split(separator: "/").first.map(String.init) ?? ""
    let sha = revisions[alias] ?? revision
    return "\(file):\(line)" + (sha.isEmpty ? "" : " · \(sha)")
  }

  func evidence(file: String, line: Int, excerpt: String) -> String? {
    guard files.contains(file), line > 0, excerpt.trimmingCharacters(in: .whitespaces).count >= 5
    else { return nil }
    let target = root.appendingPathComponent(file)
    guard let value = try? String(contentsOf: target, encoding: .utf8) else { return nil }
    let rows = value.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    guard rows.indices.contains(line - 1) else { return nil }
    let actual = rows[line - 1].trimmingCharacters(in: .whitespacesAndNewlines)
    guard actual == excerpt.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    return actual
  }
}
