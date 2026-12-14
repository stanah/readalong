import AVFoundation
import AppKit
import ScreenCaptureKit
import SwiftUI

enum DebugProcessing {
  // A machine without a video decoder can still extract the original JPEG
  // samples in a single pass, keeping at most two compressed frames in memory.
  static func jpegFrames(_ asset: AVAsset, folder: Session, report: inout DebugReport) async throws
    -> Bool
  {
    guard let track = try await asset.loadTracks(withMediaType: .video).first,
      let format = try await track.load(.formatDescriptions).first,
      CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_JPEG
    else { return false }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    guard reader.canAdd(output) else { return false }
    reader.add(output)
    guard reader.startReading() else { return false }
    defer { reader.cancelReading() }
    var pending = [(Double, Int, Int)]()
    for i in report.issues.indices {
      for j in report.issues[i].evidence.indices where report.issues[i].evidence[j].image == nil {
        pending.append((report.issues[i].evidence[j].at, i, j))
      }
    }
    var next = output.copyNextSampleBuffer()
    var frame: CMSampleBuffer?
    for (t, i, j) in pending.sorted(by: { $0.0 < $1.0 }) {
      while let sample = next, sample.presentationTimeStamp.seconds <= t {
        frame = sample
        next = output.copyNextSampleBuffer()
      }
      guard let block = frame?.dataBuffer else { continue }
      let size = CMBlockBufferGetDataLength(block)
      guard size > 2, size < 32 * 1024 * 1024 else { continue }
      var data = Data(count: size)
      let status = data.withUnsafeMutableBytes {
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
      }
      guard status == noErr, data.starts(with: [0xff, 0xd8]) else { continue }
      let name = "evidence/" + report.issues[i].code
      try privateFolder(folder.dir.appendingPathComponent(name))
      let path = name + "/\(j+1).jpg"
      try data.write(to: folder.dir.appendingPathComponent(path), options: .atomic)
      report.issues[i].evidence[j].image = path
    }
    return reader.status != .failed
  }

  static func finish(_ session: Session, options: Options, ai: Bool, child: Child) async throws
    -> DebugReport
  {
    var run = try JSONDecoder().decode(DebugRun.self, from: Data(contentsOf: session.runInfo))
    let clips: [Clip] = try readRows(session.index)
    let events: [DebugEvent] = try readRows(session.operations)
    let engine = Resident()
    var turns = [Utterance]()
    var failures = 0
    try put("", session.transcript)
    for clip in clips {
      do {
        let batch = try Transcriber.process(
          clip, session: session, opt: options, child: child, engine: engine)
        for t in batch.rejected { try append(t, session.rejected) }
        for t in batch.turns { try append(t, session.transcript) }
        turns += batch.turns
      } catch { failures += 1 }
    }
    engine.shutdown()
    if clips.isEmpty { run.warnings.append("録音区間がありません。") }
    if failures > 0 { run.warnings.append("文字起こし失敗 \(failures)区間。元音声を確認してください。") }
    return try await organize(
      session, run: run, turns: turns, events: events, options: options, ai: ai, child: child)
  }

  static func organize(
    _ session: Session, run input: DebugRun, turns: [Utterance], events: [DebugEvent],
    options: Options, ai: Bool, child: Child
  ) async throws -> DebugReport {
    var run = input
    if !events.contains(where: { $0.x != nil }) {
      run.warnings.append("対象の操作を検出できませんでした。操作の有無と記録権限を確認してください。")
    }
    if !fs.fileExists(atPath: session.movie.path) { run.video = "" }
    if run.duration <= 0 {
      run.duration = max(events.map(\.at).max() ?? 0, turns.map(\.until).max() ?? 0)
      run.warnings.append("終了情報がないため記録時間は推定値です。")
    }
    let sorted = events.sorted { $0.at < $1.at }
    var report = DebugReport(run: run, turns: turns, events: sorted)
    if ai && !child.isCancelled {
      do { try report.analyze(opt: options, child: child) } catch {
        run.warnings.append("AI整理に失敗したため端末内で分類しました。")
        report = DebugReport(run: run, turns: turns, events: sorted)
        try report.local()
      }
    } else {
      try report.local()
    }
    try await attachImages(session, report: &report)
    try session.writeDebug(run, to: session.runInfo)
    try report.export(session)
    return report
  }

  static func attachImages(_ session: Session, report: inout DebugReport) async throws {
    let run = report.run
    guard report.issues.contains(where: { $0.evidence.contains { $0.image == nil } }) else {
      return
    }
    let asset = AVURLAsset(url: session.movie)
    var extracted = false
    if !run.video.isEmpty && !report.issues.isEmpty {
      extracted = (try? await jpegFrames(asset, folder: session, report: &report)) ?? false
    }
    if !run.video.isEmpty && !extracted && !report.issues.isEmpty {
      let generator = AVAssetImageGenerator(asset: asset)
      generator.maximumSize = CGSize(width: 1600, height: 1000)
      generator.requestedTimeToleranceAfter = .zero
      generator.requestedTimeToleranceBefore = .positiveInfinity
      for i in report.issues.indices {
        let relative = "evidence/" + report.issues[i].code
        try privateFolder(session.dir.appendingPathComponent(relative))
        for j in report.issues[i].evidence.indices where report.issues[i].evidence[j].image == nil {
          let e = report.issues[i].evidence[j]
          let time = CMTime(seconds: e.at, preferredTimescale: 60000)
          guard let frame = try? await generator.image(at: time),
            let data = NSBitmapImageRep(cgImage: frame.image).representation(
              using: .png, properties: [:])
          else { continue }
          let path = relative + "/\(j+1).png"
          try data.write(to: session.dir.appendingPathComponent(path), options: .atomic)
          report.issues[i].evidence[j].image = path
        }
      }
    }
  }

  static func revise(_ session: Session, report original: DebugReport, change: DebugRevision)
    async throws -> DebugReport
  {
    var next = original
    var revision = change
    revision.title = revision.title.trimmingCharacters(in: .whitespacesAndNewlines)
    revision.editedAt = Date()
    try next.apply(revision)
    let index = revision.issue - 1
    if index >= original.issues.count
      || next.issues[index].evidence.count != original.issues[index].evidence.count
    {
      try await attachImages(session, report: &next)
    }
    do { try next.export(session) } catch {
      try? original.export(session)
      throw error
    }
    return next
  }
}

@MainActor final class DebugController: ObservableObject {
  enum Phase { case idle, starting, recording, paused, stopping, processing }
  struct Choice: Identifiable {
    var target: DebugTarget
    var label: String
    var id: UInt32 { target.id }
  }
  @Published var choices = [Choice]()
  @Published var targetID: UInt32 = 0
  @Published var phase = Phase.idle
  @Published var ai = false
  @Published var message = ""
  @Published var report: DebugReport?
  @Published var folder: Session?
  @Published var selection: UUID?
  @Published var elapsed = 0.0
  @Published var player: AVPlayer?
  @Published var changing = false
  private var process: Process?
  private var pipe: Pipe?
  private var child: Child?
  var busy: Bool { phase != .idle }
  var target: Choice? { choices.first { $0.id == targetID } }
  var issue: DebugIssue? { report?.issues.first { $0.id == selection } }

  func list() async {
    guard !busy else { return }
    message = ""
    choices = []
    targetID = 0
    do {
      let content = try await SCShareableContent.excludingDesktopWindows(
        true, onScreenWindowsOnly: true)
      let own = ProcessInfo.processInfo.processIdentifier
      guard !busy else { return }
      choices = content.windows.compactMap { win -> Choice? in
        guard let app = win.owningApplication, win.windowLayer == 0, win.frame.width > 60,
          win.frame.height > 60,
          !(app.processID == own && win.title == "Readalong デバッグ")
        else { return nil }
        let url = NSRunningApplication(processIdentifier: app.processID)?.bundleURL
        let version = url.flatMap {
          Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }
        let target = DebugTarget(
          id: win.windowID, pid: app.processID, app: app.applicationName,
          bundle: app.bundleIdentifier, version: version ?? "")
        return Choice(
          target: target, label: "\(app.applicationName)　\(win.title ?? "")　#\(win.windowID)")
      }.sorted { $0.label < $1.label }
      if choices.isEmpty { message = "対象ウィンドウを開いて再取得してください。" }
    } catch { message = "画面収録の許可を確認し、必要に応じて再起動してください。" }
  }
  func start(_ opt: Options) async {
    guard !busy, let choice = target, opt.audioValid else { return }
    requested = "ready"
    phase = .starting
    message = ""
    changing = false
    report = nil
    folder = nil
    player?.pause()
    player = nil
    selection = nil
    elapsed = 0
    let send = ai
    ai = false
    do {
      guard await AVCaptureDevice.requestAccess(for: .audio) else { throw Problem("マイクの許可が必要です。") }
      let session = try Session.make(in: Session.debugRoot)
      folder = session
      let run = DebugRun(id: UUID(), target: choice.target, duration: 0)
      try session.writeDebug(run, to: session.runInfo)
      try put("", session.operations)
      let proc = Process()
      let input = Pipe()
      proc.currentDirectoryURL = session.dir
      proc.executableURL = Bundle.main.executableURL?.deletingLastPathComponent()
        .appendingPathComponent("ReadalongCapture")
      proc.arguments = ["--record-window"]
      proc.standardInput = input
      proc.standardOutput = FileHandle.nullDevice
      proc.standardError = FileHandle.nullDevice
      try proc.run()
      process = proc
      pipe = input
      let started = Recorder.now
      var stopTime: Double?
      var ready: Double?
      let flag = session.dir.appendingPathComponent("ready")
      while proc.isRunning {
        if let state = try? String(contentsOf: flag, encoding: .utf8), phase != .stopping {
          if ready == nil {
            let origin = try? String(
              contentsOf: session.dir.appendingPathComponent("origin"), encoding: .utf8)
            ready = origin.flatMap(Double.init) ?? started
          }
          phase = state == "paused" ? .paused : .recording
          elapsed = Recorder.now - (ready ?? started)
          if state == requested { changing = false }
        }
        if phase == .stopping {
          if let stopTime {
            if Recorder.now - stopTime > 15 && proc.isRunning { proc.terminate() }
          } else {
            stopTime = Recorder.now
          }
        }
        if phase == .starting && Recorder.now - started > 30 {
          proc.terminate()
          message = "開始がタイムアウトしました。画面とマイクの許可を確認してください。"
          phase = .stopping
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
      }
      process = nil
      pipe = nil
      guard ready != nil else { throw Problem("記録を開始できません。対象ウィンドウ、画面収録とマイクの許可を確認してください。") }
      if proc.terminationStatus != 0 { message = "記録が中断されました。保存できた範囲を表示します。" }
      phase = .processing
      let job = Child()
      child = job
      let result = try await Task.detached(priority: .utility) {
        try await DebugProcessing.finish(session, options: opt, ai: send, child: job)
      }.value
      display(result, session)
    } catch { message = error.localizedDescription }
    child = nil
    phase = .idle
  }
  private var requested = "ready"
  func command(_ name: String) {
    guard let pipe, process?.isRunning == true else { return }
    if name == "stop" {
      phase = .stopping
      try? pipe.fileHandleForWriting.close()
    } else {
      requested = name == "pause" ? "paused" : "ready"
      do {
        try pipe.fileHandleForWriting.write(contentsOf: Data((name + "\n").utf8))
        changing = true
      } catch { message = "切り替えに失敗しました。記録を終了してください。" }
    }
  }
  func display(_ result: DebugReport, _ session: Session) {
    player?.pause()
    folder = session
    report = result
    selection = result.issues.first?.id
    elapsed = result.run.duration
    player = result.run.video.isEmpty ? nil : AVPlayer(url: session.movie)
    if let first = issue?.evidence.first { seek(first.at) }
  }
  func saveRevision(_ change: DebugRevision, sessionID: UUID) async throws {
    guard !busy, let folder, let report, report.run.id == sessionID else {
      throw Problem("編集中の記録が変更されました。")
    }
    phase = .processing
    defer { phase = .idle }
    let updated = try await DebugProcessing.revise(folder, report: report, change: change)
    self.report = updated
    selection = updated.issues[change.issue - 1].id
    if let n = change.speech.last { seek(updated.turns[n].at) }
  }

  func seek(_ t: Double) {
    player?.pause()
    player?.seek(
      to: CMTime(seconds: t, preferredTimescale: 60000), toleranceBefore: .zero,
      toleranceAfter: .zero)
  }
  func archives() -> [URL] {
    ((try? fs.contentsOfDirectory(at: Session.debugRoot, includingPropertiesForKeys: nil)) ?? [])
      .filter { fs.fileExists(atPath: $0.appendingPathComponent("issues.json").path) }
      .sorted { $0.lastPathComponent > $1.lastPathComponent }
  }
  func restore(_ dir: URL) {
    guard !busy else { return }
    do {
      let session = Session(dir: dir)
      let run = try JSONDecoder().decode(DebugRun.self, from: Data(contentsOf: session.runInfo))
      let items = try JSONDecoder().decode(
        [DebugIssue].self, from: Data(contentsOf: dir.appendingPathComponent("issues.json")))
      guard
        items.enumerated().allSatisfy({ n, item in
          item.sessionID == run.id && !item.history.isEmpty && item.current.issue == n + 1
        })
      else {
        throw Problem("問題履歴を確認できません。")
      }
      message = ""
      display(
        DebugReport(
          run: run, turns: try readRows(session.transcript),
          events: try readRows(session.operations), issues: items), session)
    } catch { message = error.localizedDescription }
  }
}
