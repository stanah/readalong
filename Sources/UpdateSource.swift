import Darwin
import Foundation

enum UpdateSource: Equatable, Sendable {
  case local(URL)
  case github

  func manifest() throws -> Data {
    try fetch("latest.json", limit: 16 * 1024, timeout: 20)
  }

  func archive() throws -> Data {
    try fetch("Readalong.zip", limit: 32 * 1024 * 1024, timeout: 120)
  }

  private func fetch(_ name: String, limit: Int, timeout: Int) throws -> Data {
    let deadline = DispatchTime.now() + .seconds(timeout)
    switch self {
    case .local(let folder):
      guard folder.isFileURL else { throw Problem("更新フォルダが無効です。") }
      let file = folder.appendingPathComponent(name)
      let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else { throw Problem("Mac 内の更新ファイルを開けません。") }
      defer { close(fd) }
      var info = stat()
      guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        throw Problem("更新ファイルの形式が無効です。")
      }
      guard info.st_size <= limit else { throw Problem("更新ファイルが大きすぎます。") }
      return try Self.readBounded(fd, limit: limit, deadline: deadline)
    case .github:
      return try Self.download(name, limit: limit, deadline: deadline)
    }
  }

  private static func download(_ name: String, limit: Int, deadline: DispatchTime) throws -> Data {
    let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
    guard let gh = paths.first(where: { fs.isExecutableFile(atPath: $0) }) else {
      throw Problem("GitHub CLI（gh）が見つかりません。Mac 内の更新も利用できます。")
    }
    let folder = fs.temporaryDirectory.appendingPathComponent(
      "Readalong-Update-" + UUID().uuidString)
    try privateFolder(folder)
    defer { try? fs.removeItem(at: folder) }

    // Use the existing GitHub CLI login. Never pass meeting data or a project directory to gh.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: gh)
    process.arguments = [
      "api", "--hostname", "github.com", "--method", "GET",
      "-H", "Accept: application/vnd.github.raw+json",
      "repos/stanah/readalong/contents/\(name)?ref=updates",
    ]
    process.currentDirectoryURL = folder
    process.environment = [
      "HOME": home.path, "TMPDIR": folder.path,
      "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "LANG": "en_US.UTF-8",
      "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1",
      "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GIT_TERMINAL_PROMPT": "0",
    ]
    let pipe = Pipe()
    let done = DispatchSemaphore(value: 0)
    process.standardOutput = pipe
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.terminationHandler = { _ in done.signal() }
    do { try process.run() } catch { throw Problem("GitHub CLI を起動できません。") }
    defer {
      try? pipe.fileHandleForReading.close()
      if process.isRunning {
        process.terminate()
        if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
          kill(process.processIdentifier, SIGKILL)
        }
      }
    }
    let data = try readBounded(
      pipe.fileHandleForReading.fileDescriptor, limit: limit, deadline: deadline)
    guard done.wait(timeout: deadline) == .success else { throw Problem("更新の取得がタイムアウトしました。") }
    guard process.terminationStatus == 0 else {
      throw Problem("GitHub から取得できません。接続、gh のログイン、stanah/readalong の閲覧権限を確認してください。")
    }
    return data
  }

  // Enforce the limit during transfer, even if a file changes after its size was checked.
  private static func readBounded(_ fd: Int32, limit: Int, deadline: DispatchTime) throws -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: min(limit + 1, 65536))
    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    while true {
      try Task.checkCancellation()
      guard DispatchTime.now() < deadline else { throw Problem("更新の取得がタイムアウトしました。") }
      let ready = poll(&descriptor, 1, 200)
      if ready == 0 || (ready < 0 && errno == EINTR) { continue }
      guard ready > 0 else { throw Problem("更新ファイルを読み取れません。") }
      let size = min(buffer.count, limit + 1 - data.count)
      let count = Darwin.read(fd, &buffer, size)
      if count == 0 { return data }
      if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
      guard count > 0 else { throw Problem("更新ファイルを読み取れません。") }
      guard data.count + count <= limit else { throw Problem("更新ファイルが大きすぎます。") }
      data.append(contentsOf: buffer.prefix(count))
    }
  }
}
