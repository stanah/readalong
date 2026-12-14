import CryptoKit
import Darwin
import Foundation

struct Release: Codable, Equatable, Sendable {
  let version: String
  let build: Int
  let sha256: String
  let signature: String

  static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  var message: Data { Data("Readalong-v1\n\(build)\n\(version)\n\(sha256)\n".utf8) }

  static func read(_ data: Data, publicKey: String = readalongPublicKey) throws -> Release {
    guard let info = try? JSONDecoder().decode(Self.self, from: data),
      info.build > 0, info.version.count <= 40,
      info.version.components(separatedBy: ".").count == 3,
      info.version.components(separatedBy: ".").allSatisfy({ s in
        UInt(s).map { String($0) == s } ?? false
      }),
      info.sha256.utf8.count == 64, info.sha256.allSatisfy({ "0123456789abcdef".contains($0) }),
      let bytes = Data(base64Encoded: publicKey),
      let key = try? Curve25519.Signing.PublicKey(rawRepresentation: bytes),
      let sig = Data(base64Encoded: info.signature), key.isValidSignature(sig, for: info.message)
    else { throw Problem("更新情報の署名を確認できません。現在の版を引き続き使えます。") }
    return info
  }
}

struct Upgrade {
  static let identifier = "dev.stanah.readalong"
  static let local = Bundle.main.bundleURL.deletingLastPathComponent()
    .appendingPathComponent("ReadalongUpdates", isDirectory: true)
  static let version =
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "開発版"
  static let build =
    Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

  // Read Info.plist from disk, as Bundle can cache a replaced bundle's old metadata.
  static func info(_ app: URL) throws -> (version: String, build: Int) {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard app.lastPathComponent == "Readalong.app", app.isFileURL,
      (try app.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])).isSymbolicLink
        == false,
      let data = try? Data(contentsOf: plist),
      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      dict["CFBundleIdentifier"] as? String == identifier,
      dict["CFBundleExecutable"] as? String == "Readalong",
      let version = dict["CFBundleShortVersionString"] as? String,
      let raw = dict["CFBundleVersion"] as? String, let build = Int(raw), build > 0
    else { throw Problem("更新対象の Readalong.app を確認できません。") }
    return (version, build)
  }

  let target: URL
  let priorBuild: Int
  let release: Release
  let source: UpdateSource

  private func run(_ program: String, _ args: [String], at dir: URL) throws {
    _ = try Child().run(program, args, cwd: dir, seconds: 45, local: true)
  }
  private func verify(_ app: URL) throws {
    let next = try Self.info(app)
    guard next.version == release.version, next.build == release.build,
      ["Readalong", "ReadalongASR", "ReadalongCapture"].allSatisfy({
        fs.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/" + $0).path)
      })
    else { throw Problem("配布されたアプリと更新情報が一致しません。") }
    try run(
      "/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path],
      at: app.deletingLastPathComponent())
  }

  // The staging directory is private and on the same volume as the running app.
  // Authenticate the archive before extraction. Never run a downloaded installation script.
  func prepare() throws -> Replacement {
    let current = try Self.info(target)
    guard current.build == priorBuild, release.build > current.build else {
      throw Problem("現在の版がすでに変わっています。再起動してから確認してください。")
    }
    let checked = try Release.read(source.manifest())
    guard checked == release else { throw Problem("更新情報が変わりました。もう一度確認してください。") }
    let data = try source.archive()
    guard Release.digest(data) == checked.sha256 else {
      throw Problem("更新ファイルの内容が一致しません。現在の版を保持しました。")
    }
    let directory = target.deletingLastPathComponent().appendingPathComponent(
      ".readalong-\(UUID().uuidString)", isDirectory: true)
    do {
      try fs.createDirectory(
        at: directory, withIntermediateDirectories: false,
        attributes: [.posixPermissions: 0o700])
    } catch { throw Problem("この場所では更新できません。書き込み可能な場所に Readalong.app を移動してください。") }
    let replacement = Replacement(
      target: target, directory: directory, old: current.build, new: checked.build)
    do {
      let archive = directory.appendingPathComponent("payload.zip")
      try data.write(to: archive, options: .withoutOverwriting)
      try run(
        "/usr/bin/ditto", ["-x", "-k", "--noextattr", "--norsrc", archive.path, directory.path],
        at: directory)
      try verify(replacement.staged)
      try fs.removeItem(at: archive)
      return replacement
    } catch {
      replacement.discard()
      throw error
    }
  }

  struct Replacement: Sendable {
    let target: URL
    let directory: URL
    let old: Int
    let new: Int
    var staged: URL { directory.appendingPathComponent("Readalong.app", isDirectory: true) }

    // Refuse a concurrent replacement. The filesystem swap either exchanges both paths or neither.
    private func exchange(from a: Int, to b: Int) throws {
      guard try Upgrade.info(target).build == a, try Upgrade.info(staged).build == b,
        renamex_np(target.path, staged.path, UInt32(RENAME_SWAP)) == 0
      else {
        throw Problem("アプリを入れ替えられません。保存場所とアクセス権を確認してください。")
      }
    }
    func apply() throws { try exchange(from: old, to: new) }
    func rollBack() throws { try exchange(from: new, to: old) }
    func discard() { try? fs.removeItem(at: directory) }
  }
}
