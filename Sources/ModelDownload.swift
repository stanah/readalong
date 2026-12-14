import CryptoKit
import Darwin
import Foundation

/// One cancellable request. Only a signed-in-app catalog entry supplies the URL, size and digest.
final class ModelDownload: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  private var started = false
  private var active: URLSessionTask?

  func cancel() {
    let task = lock.withLock {
      cancelled = true
      return active
    }
    task?.cancel()
  }

  static func allowed(_ url: URL, redirect: Bool) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
      url.user == nil, url.password == nil, url.port == nil || url.port == 443
    else { return false }
    if redirect {
      return host == "huggingface.co" || host.hasSuffix(".huggingface.co")
        || host == "hf.co" || host.hasSuffix(".hf.co")
    }
    return host == "huggingface.co" && url.path.contains("/resolve/") && url.pathExtension == "bin"
  }

  func fetch(
    url: URL, bytes: Int64, sha256: String, destination: URL,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    guard Self.allowed(url, redirect: false), destination.isFileURL,
      destination.pathExtension == "bin", bytes > 0, sha256.utf8.count == 64,
      sha256.allSatisfy({ "0123456789abcdef".contains($0) })
    else { throw Problem("モデルの配布情報を確認できません。") }
    try lock.withLock {
      guard !cancelled else { throw CancellationError() }
      guard !started else { throw Problem("新しいダウンロードを開始してください。") }
      started = true
    }
    try await withTaskCancellationHandler {
      do {
        try check()
        let dir = destination.deletingLastPathComponent()
        try privateFolder(dir)
        guard (try dir.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false
        else { throw Problem("モデルの保存先フォルダを確認してください。") }
        if try regularSize(destination) == bytes, try matches(destination, bytes, sha256) {
          progress(bytes)
          return
        }
        let free = try? fs.attributesOfFileSystem(forPath: dir.path)[.systemFreeSize] as? NSNumber
        try Self.ensureSpace(bytes: bytes, available: free?.int64Value)

        let partial = dir.appendingPathComponent(".download-\(UUID().uuidString).part")
        let fd = open(partial.path, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem("モデルの一時ファイルを作成できません。") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer {
          try? file.close()
          try? fs.removeItem(at: partial)
        }
        try await receive(url, bytes, file, progress)
        try file.close()
        try check()
        progress(bytes)
        try install(partial, bytes: bytes, sha256: sha256, destination: destination)
      } catch {
        try check()
        if error is CancellationError { throw CancellationError() }
        if let problem = error as? Problem { throw problem }
        if error is URLError { throw Problem("モデルを取得できませんでした。通信環境を確認して再試行してください。") }
        throw Problem("モデルを保存できませんでした。空き容量とフォルダの権限を確認してください。")
      }
    } onCancel: {
      self.cancel()
    }
  }

  static func ensureSpace(bytes: Int64, available: Int64?) throws {
    // If the filesystem does not report free space, the write still fails safely on ENOSPC.
    guard let available else { return }
    if available < bytes || available - bytes < 64_000_000 {
      throw Problem("モデルの保存にはファイル容量に加えて 64 MB の空きが必要です。")
    }
  }

  private func check() throws {
    if lock.withLock({ cancelled }) || Task.isCancelled { throw CancellationError() }
  }

  private func regularSize(_ url: URL) throws -> Int64? {
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if errno == ENOENT { return nil }
      throw Problem("既存のモデルファイルを確認できません。")
    }
    guard (info.st_mode & S_IFMT) == S_IFREG else { throw Problem("モデルの保存先に通常ファイル以外の項目があります。") }
    return info.st_size
  }

  private func matches(_ path: URL, _ bytes: Int64, _ sha256: String) throws -> Bool {
    let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw Problem("モデルを検証用に開けません。") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var hash = SHA256()
    var count: Int64 = 0
    while true {
      try check()
      guard let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
      count += Int64(chunk.count)
      guard count <= bytes else { return false }
      hash.update(data: chunk)
    }
    return count == bytes && hash.finalize().map { String(format: "%02x", $0) }.joined() == sha256
  }

  // The partial file lives beside the destination. Cancellation and the atomic rename are serialized.
  func install(_ partial: URL, bytes: Int64, sha256: String, destination: URL) throws {
    try check()
    guard try regularSize(partial) == bytes, try matches(partial, bytes, sha256) else {
      throw Problem("モデルのサイズまたは SHA-256 が一致しません。もう一度ダウンロードしてください。")
    }
    _ = try regularSize(destination)
    try lock.withLock {
      guard !cancelled, !Task.isCancelled else { throw CancellationError() }
      guard rename(partial.path, destination.path) == 0 else { throw Problem("モデルを保存できませんでした。") }
    }
  }

  private func receive(
    _ url: URL, _ expected: Int64, _ file: FileHandle,
    _ progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 4 * 60 * 60
    defer { lock.withLock { active = nil } }
    try await withCheckedThrowingContinuation { (end: CheckedContinuation<Void, Error>) in
      let receiver = Receiver(expected, file, progress, end)
      let session = URLSession(configuration: config, delegate: receiver, delegateQueue: nil)
      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      let task = session.dataTask(with: request)
      lock.withLock {
        active = task
        if cancelled { task.cancel() } else { task.resume() }
      }
    }
  }

  // All callbacks run on URLSession's private serial delegate queue.
  private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let expected: Int64
    let file: FileHandle
    let progress: @Sendable (Int64) -> Void
    let end: CheckedContinuation<Void, Error>
    var received: Int64 = 0
    var failure: Error?
    var lastReport: TimeInterval = 0
    var redirects = 0

    init(
      _ expected: Int64, _ file: FileHandle, _ progress: @escaping @Sendable (Int64) -> Void,
      _ end: CheckedContinuation<Void, Error>
    ) {
      self.expected = expected
      self.file = file
      self.progress = progress
      self.end = end
    }
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      redirects += 1
      guard redirects <= 8, let url = request.url, ModelDownload.allowed(url, redirect: true) else {
        failure = Problem("許可されていないダウンロード先への転送を中止しました。")
        completionHandler(nil)
        return
      }
      var clean = URLRequest(url: url)
      clean.httpMethod = "GET"
      clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      completionHandler(clean)
    }
    func urlSession(
      _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
      completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
      guard failure == nil, let http = response as? HTTPURLResponse, http.statusCode == 200,
        let url = http.url, ModelDownload.allowed(url, redirect: true),
        http.expectedContentLength < 0 || http.expectedContentLength == expected
      else {
        failure = failure ?? Problem("モデルの配布先から正しいファイルを取得できませんでした。")
        completionHandler(.cancel)
        return
      }
      completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      guard failure == nil else { return }
      guard Int64(data.count) <= expected - received else {
        failure = Problem("モデルの配布サイズを超えたため取得を中止しました。")
        dataTask.cancel()
        return
      }
      do { try file.write(contentsOf: data) } catch {
        failure = Problem("モデルの書き込みに失敗しました。空き容量を確認してください。")
        dataTask.cancel()
        return
      }
      received += Int64(data.count)
      let now = ProcessInfo.processInfo.systemUptime
      if received < expected && now - lastReport >= 0.2 {
        progress(received)
        lastReport = now
      }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?)
    {
      session.finishTasksAndInvalidate()
      if let error = failure ?? error {
        end.resume(throwing: error)
      } else if received != expected {
        end.resume(throwing: Problem("モデルの取得が途中で終了しました。再試行してください。"))
      } else {
        end.resume()
      }
    }
  }
}
