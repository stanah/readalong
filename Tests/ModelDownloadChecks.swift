import CryptoKit
import Foundation

enum ModelDownloadChecks {
  static func run(in root: URL) async throws {
    let folder = root.appendingPathComponent("offline-model-tests")
    try privateFolder(folder)
    defer { try? fs.removeItem(at: folder) }
    let model = folder.appendingPathComponent("test.bin")
    let partial = folder.appendingPathComponent("new.part")
    let previous = Data("existing model".utf8)
    let fixture = Data(repeating: 0xa5, count: 1024 * 1024 + 11)
    let count = Int64(fixture.count)
    let sha = SHA256.hash(data: fixture).map { String(format: "%02x", $0) }.joined()
    try previous.write(to: model)
    try fixture.write(to: partial)

    func unchanged() throws {
      let retained = try Data(contentsOf: model)
      precondition(retained == previous)
    }
    func denied(_ operation: () throws -> Void) throws {
      do {
        try operation()
        preconditionFailure("unexpected file replacement")
      } catch is Problem {}
      try unchanged()
    }
    try denied {
      try ModelDownload().install(partial, bytes: count - 1, sha256: sha, destination: model)
    }
    try denied {
      try ModelDownload().install(
        partial, bytes: count, sha256: String(repeating: "0", count: 64), destination: model)
    }
    let link = folder.appendingPathComponent("link.bin")
    try fs.createSymbolicLink(at: link, withDestinationURL: model)
    try denied {
      try ModelDownload().install(partial, bytes: count, sha256: sha, destination: link)
    }
    let job = ModelDownload()
    job.cancel()
    do {
      try job.install(partial, bytes: count, sha256: sha, destination: model)
      preconditionFailure("cancelled operation replaced the model")
    } catch is CancellationError {}
    try unchanged()

    let source = URL(string: "https://huggingface.co/example/public/resolve/main/sample.bin")!
    precondition(ModelDownload.allowed(source, redirect: false))
    for host in ["hf.co", "cdn-lfs.huggingface.co", "cas-bridge.xethub.hf.co", "us.aws.cdn.hf.co"] {
      let cdn = URL(string: "https://\(host)/resolve/file.bin?ticket=example")!
      precondition(ModelDownload.allowed(cdn, redirect: true))
      precondition(!ModelDownload.allowed(cdn, redirect: false))
    }
    for item in [
      "http://huggingface.co", "https://hf.co.example.org",
      "https://bad@huggingface.co", "https://huggingface.co:8443",
      "https://malicious-hf.co", "file:///tmp",
    ] {
      let address = URL(string: item + "/owner/repo/resolve/main/file.bin")!
      precondition(!ModelDownload.allowed(address, redirect: true))
      precondition(!ModelDownload.allowed(address, redirect: false))
    }
    do {
      try await job.fetch(url: source, bytes: count, sha256: sha, destination: model) { _ in
        preconditionFailure("unexpected download progress")
      }
      preconditionFailure("cancelled request accepted")
    } catch is CancellationError {}
    try unchanged()
    try ModelDownload().install(partial, bytes: count, sha256: sha, destination: model)
    let installed = try Data(contentsOf: model)
    precondition(installed == fixture && !fs.fileExists(atPath: partial.path))
    print(
      "PASS: model source and redirect restrictions, digest, size, symlink, cancellation and atomic installation"
    )
  }
}
