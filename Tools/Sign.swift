import CryptoKit
import Darwin
import Foundation

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

func privateKey(_ path: String, create: Bool) throws -> Curve25519.Signing.PrivateKey {
  guard path.hasPrefix("/") else { fail("署名鍵は絶対パスで指定してください。") }
  let file = URL(fileURLWithPath: path).standardizedFileURL
  let dir = file.deletingLastPathComponent().resolvingSymlinksInPath()
  let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent()
  guard dir.path != root.path, !dir.path.hasPrefix(root.path + "/") else {
    fail("署名鍵の保存先にはリポジトリ外のフォルダを指定してください。")
  }
  let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
  guard attrs[.type] as? FileAttributeType == .typeDirectory,
    (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
    let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0
  else { fail("署名鍵用に本人だけがアクセスできるフォルダを用意してください（権限 700）。") }

  let flags = O_NOFOLLOW | O_CLOEXEC | (create ? O_WRONLY | O_CREAT | O_EXCL : O_RDONLY | O_NONBLOCK)
  let fd = open(file.path, flags, 0o600)
  guard fd >= 0 else {
    fail(create ? "署名鍵を新規作成できません。既存のファイルは上書きしません。" : "署名鍵を開けません。")
  }
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  defer { try? handle.close() }
  var info = stat()
  guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
    info.st_mode & 0o077 == 0, info.st_nlink == 1 else { fail("署名鍵の種類または権限を確認してください。") }
  if create {
    let key = Curve25519.Signing.PrivateKey()
    try handle.write(contentsOf: key.rawRepresentation)
    try handle.synchronize()
    return key
  }
  guard info.st_size == 32, let bytes = try handle.read(upToCount: 32) else {
    fail("署名鍵のサイズを確認してください。")
  }
  return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
}

struct Manifest: Encodable {
  let version: String
  let build: Int
  let sha256: String
  let signature: String
}

func sign(_ args: [String]) throws {
  let key = try privateKey(args[2], create: false)
  let publicText = key.publicKey.rawRepresentation.base64EncodedString()
  let pin = try String(contentsOfFile: args[3], encoding: .utf8)
  guard pin.components(separatedBy: .newlines).contains(where: {
    $0.trimmingCharacters(in: .whitespaces) == "let readalongPublicKey = \"\(publicText)\""
  }) else { fail("更新用の公開鍵と署名鍵が一致しません。") }
  guard let build = Int(args[5]), build > 0, String(build) == args[5] else {
    fail("ビルド番号には正の整数を使用してください。")
  }
  let version = args[6]
  let numbers = version.components(separatedBy: ".")
  guard numbers.count == 3, numbers.allSatisfy({ n in
    guard let value = UInt(n) else { return false }
    return String(value) == n
  }) else { fail("バージョンを 0.0.0 の形式で指定してください。") }
  let data = try Data(contentsOf: URL(fileURLWithPath: args[4]), options: .mappedIfSafe)
  let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  let payload = Data("Readalong-v1\n\(build)\n\(version)\n\(sha256)\n".utf8)
  let signature = try key.signature(for: payload)
  guard key.publicKey.isValidSignature(signature, for: payload) else { fail("更新署名の検証に失敗しました。") }
  let manifest = Manifest(version: version, build: build, sha256: sha256, signature: signature.base64EncodedString())
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  var json = try encoder.encode(manifest)
  json.append(10)
  try json.write(to: URL(fileURLWithPath: args[7]), options: .withoutOverwriting)
}

do {
  let args = CommandLine.arguments
  if args.count == 3, args[1] == "init" {
    let key = try privateKey(args[2], create: true)
    print(key.publicKey.rawRepresentation.base64EncodedString())
  } else if args.count == 8, args[1] == "sign" {
    try sign(args)
  } else {
    fail("Usage: swift Tools/Sign.swift init KEY_PATH | sign KEY_PATH PUBLIC_KEY_FILE ZIP BUILD VERSION MANIFEST")
  }
} catch {
  fail("更新署名の処理に失敗しました。\(error.localizedDescription)")
}
