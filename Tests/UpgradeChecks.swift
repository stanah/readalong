import CryptoKit
import Foundation

enum UpgradeChecks {
  static func reject<T>(_ fn: () throws -> T) {
    do {
      _ = try fn()
      preconditionFailure("invalid update accepted")
    } catch {}
  }
  @MainActor static func run(in root: URL) throws {
    let key = Curve25519.Signing.PrivateKey()
    let pub = key.publicKey.rawRepresentation.base64EncodedString()
    let stub = Release(
      version: "1.2.3", build: 123, sha256: Release.digest(Data("abc".utf8)), signature: "")
    let sig = try key.signature(for: stub.message).base64EncodedString()
    let item = Release(
      version: stub.version, build: stub.build, sha256: stub.sha256, signature: sig)
    let signed = try JSONEncoder().encode(item)
    let decoded = try Release.read(signed, publicKey: pub)
    precondition(decoded == item)
    reject { try Release.read(signed) }
    let changed = String(decoding: signed, as: UTF8.self).replacingOccurrences(
      of: "1.2.3", with: "1.3.3")
    reject { try Release.read(Data(changed.utf8), publicKey: pub) }
    let input = root.appendingPathComponent("sample-updates")
    try privateFolder(input)
    let src = UpdateSource.local(input)
    reject { try src.manifest() }
    let info = input.appendingPathComponent("latest.json")
    try Data(repeating: 0, count: 16385).write(to: info)
    reject { try src.manifest() }
    try fs.removeItem(at: info)
    try fs.createSymbolicLink(at: info, withDestinationURL: input)
    reject { try src.manifest() }
    let s = Studio()
    s.installingUpdate = true
    precondition(s.locked)
    s.installingUpdate = false
    s.state = .recording
    precondition(s.locked)
    s.state = .paused
    precondition(s.locked)
    s.state = .review
    s.pending = 2
    precondition(s.locked)
    print("PASS: Ed25519 verification, tampering, local input limits and recording lock")
    let env = ProcessInfo.processInfo.environment
    guard let releaseDir = env["TEST_UPDATE"], let oldApp = env["TEST_OLD_APP"] else { return }
    let target = root.appendingPathComponent("Readalong.app")
    try fs.copyItem(at: URL(fileURLWithPath: oldApp), to: target)
    let source = UpdateSource.local(URL(fileURLWithPath: releaseDir))
    let release = try Release.read(source.manifest())
    let version = try Upgrade.info(target)
    let task = Upgrade(target: target, priorBuild: version.build, release: release, source: source)
    let app = try task.prepare()
    try app.apply()
    let updated = try Upgrade.info(target)
    precondition(updated.version == release.version && updated.build == release.build)
    reject { try task.prepare() }
    reject {
      try Upgrade(target: target, priorBuild: updated.build, release: release, source: source)
        .prepare()
    }
    try app.rollBack()
    let previous = try Upgrade.info(target)
    precondition(previous == version)
    app.discard()
    try fs.removeItem(at: info)
    try source.manifest().write(to: info)
    try Data("bad payload".utf8).write(to: input.appendingPathComponent("Readalong.zip"))
    reject {
      try Upgrade(target: target, priorBuild: version.build, release: release, source: src)
        .prepare()
    }
    let unchanged = try Upgrade.info(target)
    precondition(unchanged == version)
    print(
      "PASS: actual signed app \(version.version) → \(release.version), repeat blocked, rollback, corrupt download rejected"
    )
  }
}
