import Darwin
import Foundation

/// One serialized decoder per session. Calls run off the main thread, but shutdown
/// never waits for decoding and can invalidate an in-flight request from the UI.
final class Resident: @unchecked Sendable {
  private struct Config: Equatable {
    let model: String
    let language: String
    let cpu: Bool
  }

  private let requests = NSLock()
  private let state = NSLock()
  private var generation = 0
  private var worker: Worker?
  private var label = ""
  var status: String { state.withLock { label } }

  deinit { shutdown() }

  func shutdown() {
    state.withLock {
      generation &+= 1
      worker?.stop()
      worker = nil
      label = ""
    }
  }

  // Start reading the model while the first audio segment is being captured.
  // A failed launch is handled by the regular, fail-closed recognition path.
  func prepare(opt: Options) {
    let ticket = state.withLock { generation }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      guard
        let helper = Bundle.main.executableURL?.deletingLastPathComponent()
          .appendingPathComponent("ReadalongASR"), fs.isExecutableFile(atPath: helper.path)
      else { return }
      requests.lock()
      defer { requests.unlock() }
      guard state.withLock({ ticket == generation && worker == nil }) else { return }
      let config = Config(model: opt.model, language: opt.language, cpu: opt.cpu)
      guard let started = try? Worker(helper: helper, config: config, cpu: opt.cpu) else { return }
      state.withLock {
        if ticket == generation { worker = started } else { started.stop() }
      }
    }
  }

  func recognize(wav: URL, opt: Options, child: Child) throws -> WhisperResult {
    let ticket = state.withLock { generation }
    requests.lock()
    defer { requests.unlock() }
    guard
      let helper = Bundle.main.executableURL?.deletingLastPathComponent()
        .appendingPathComponent("ReadalongASR"), fs.isExecutableFile(atPath: helper.path)
    else { throw Problem("常駐エンジンがありません。") }
    let config = Config(model: opt.model, language: opt.language, cpu: opt.cpu)
    var request = try JSONEncoder().encode(["wav": wav.path, "prompt": opt.vocabulary])
    request.append(10)
    guard request.count < 8192 else { throw Problem("認識用の語彙が長すぎます。") }

    // Keep a successful CPU retry alive for this configuration, even in auto mode.
    var cpu = opt.cpu
    while true {
      let decoder = try state.withLock {
        guard ticket == generation, !child.isCancelled else { throw CancellationError() }
        if let worker, worker.config == config, worker.process.isRunning { return worker }
        worker?.stop()
        worker = nil
        label = ""
        let started = try Worker(helper: helper, config: config, cpu: cpu)
        worker = started
        return started
      }
      do {
        // Serialize this small write with shutdown closing stdin.
        try state.withLock {
          guard ticket == generation, !child.isCancelled else { throw CancellationError() }
          try decoder.send(request)
        }
        let response = try decoder.receive {
          child.isCancelled || self.state.withLock { ticket != self.generation }
        }
        struct Metadata: Decodable { let backend: String }
        let backend = try JSONDecoder().decode(Metadata.self, from: response).backend
        let result = try JSONDecoder().decode(WhisperResult.self, from: response)
        try state.withLock {
          guard generation == ticket, !child.isCancelled else { throw CancellationError() }
          label = "\(backend) · 常駐"
        }
        return result
      } catch {
        try state.withLock {
          guard generation == ticket else { throw CancellationError() }
          decoder.stop()
          worker = nil
          label = ""
        }
        if child.isCancelled { throw CancellationError() }
        guard !decoder.cpu, !(error is CancellationError) else { throw error }
        cpu = true
      }
    }
  }

  private final class Worker {
    let config: Config
    let cpu: Bool
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(helper: URL, config: Config, cpu: Bool) throws {
      self.config = config
      self.cpu = cpu
      process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
      process.arguments = [
        "-p", "(version 1)(allow default)(deny network*)", helper.path,
        config.model, config.language, cpu ? "cpu" : "auto",
      ]
      process.currentDirectoryURL = helper.deletingLastPathComponent()
      process.environment = [
        "HOME": home.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
        "TMPDIR": fs.temporaryDirectory.path,
      ]
      process.standardInput = input
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      // An unexpected helper exit must throw EPIPE, never terminate the app.
      guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
        throw Problem("文字起こし用のパイプを準備できません。")
      }
      try process.run()
    }

    func stop() {
      // Closing the pipe releases a warm model normally. Bound cleanup even
      // when the model is still loading or an accelerator call is stuck.
      try? input.fileHandleForWriting.close()
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { [process] in
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }

    func send(_ data: Data) throws {
      try input.fileHandleForWriting.write(contentsOf: data)
    }

    func receive(cancelled: () -> Bool) throws -> Data {
      let deadline = DispatchTime.now() + (cpu ? 150 : 90)
      var fd = pollfd(
        fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
      var bytes = [UInt8](repeating: 0, count: 4096)
      var response = Data()
      while response.count < 1_048_576 {
        guard !cancelled() else { throw CancellationError() }
        guard DispatchTime.now() < deadline else { throw Problem("文字起こしがタイムアウトしました。") }
        let ready = poll(&fd, 1, 100)
        if ready == 0 || (ready < 0 && errno == EINTR) { continue }
        guard ready > 0 else { throw Problem("文字起こしの応答を取得できません。") }
        let count = read(fd.fd, &bytes, bytes.count)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { throw Problem("常駐エンジンが終了しました。") }
        response.append(contentsOf: bytes.prefix(count))
        if response.last == 10 { return response }
      }
      throw Problem("文字起こしの応答が大きすぎます。")
    }
  }
}
