import AVFoundation
import AppKit
import ScreenCaptureKit

// All writer state and event persistence are serialized. Do not retain the
// SCStream's surfaces: holding onto its frame pool can stall the target.
final class MovieSink: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
  let queue = DispatchQueue(label: "readalong.debug.video")
  let session: Session
  let origin: Double
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  var jpeg: DebugJPEG?
  let adaptor: AVAssetWriterInputPixelBufferAdaptor
  var paused = false
  var lastTime = -1.0
  var lastChange = -1.0
  var fingerprint = [Int]()
  var failed = false
  var dropped = 0
  var onFailure: () -> Void = {}
  init(_ session: Session, origin: Double, width: Int, height: Int) throws {
    self.session = session
    self.origin = origin
    writer = try AVAssetWriter(outputURL: session.movie, fileType: .mov)
    input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [
          AVVideoAverageBitRateKey: 1_600_000, AVVideoMaxKeyFrameIntervalKey: 10,
        ],
      ])
    input.expectsMediaDataInRealTime = true
    adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input, sourcePixelBufferAttributes: nil)
    super.init()
    guard writer.canAdd(input) else { throw Problem("動画入力を初期化できません。") }
    writer.add(input)
    writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
    guard writer.startWriting() else { throw Problem("動画を保存できません。") }
    writer.startSession(atSourceTime: .zero)
  }
  func fail() {
    guard !failed else { return }
    failed = true
    onFailure()
  }
  func record(_ event: DebugEvent) {
    do { try append(event, session.operations) } catch { fail() }
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    queue.async { self.fail() }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, !paused, !failed, sample.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]], let status = attachments.first?[.status] as? Int,
      status == SCFrameStatus.complete.rawValue, let pixel = sample.imageBuffer
    else { return }
    frame(pixel, at: sample.presentationTimeStamp.seconds - origin)
  }
  func frame(_ pixel: CVPixelBuffer, at time: Double) {
    guard time.isFinite, time >= 0, time > lastTime, !paused, !failed else { return }
    let pts = CMTime(seconds: time, preferredTimescale: 60000)
    if let jpeg {
      guard jpeg.input.isReadyForMoreMediaData else {
        dropped += 1
        return
      }
      guard jpeg.write(pixel, at: pts) else {
        fail()
        return
      }
    } else {
      guard input.isReadyForMoreMediaData else {
        dropped += 1
        return
      }
      if !adaptor.append(pixel, withPresentationTime: pts) {
        guard lastTime < 0 else {
          fail()
          return
        }
        if writer.status == .writing { writer.cancelWriting() }
        let url = session.dir.appendingPathComponent("fallback.mov")
        guard
          let replacement = try? DebugJPEG(
            url: url, width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel)),
          replacement.write(pixel, at: pts)
        else {
          fail()
          return
        }
        jpeg = replacement
      }
    }
    lastTime = time
    // Compare a sparse grid. A visual change is not proof of navigation.
    guard CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return }
    defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(pixel)?.assumingMemoryBound(to: UInt8.self) else {
      return
    }
    let stride = CVPixelBufferGetBytesPerRow(pixel)
    var next = [Int]()
    for row in 0..<18 {
      for column in 0..<32 {
        let y = (2 * row + 1) * CVPixelBufferGetHeight(pixel) / 36
        let x = (2 * column + 1) * CVPixelBufferGetWidth(pixel) / 64
        let p = base + y * stride + x * 4
        next.append((Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4)
      }
    }
    if fingerprint.isEmpty
      || (time - lastChange >= 0.5
        && zip(next, fingerprint).filter({ abs($0 - $1) > 26 }).count >= 46)
    {
      record(DebugEvent(time, fingerprint.isEmpty ? "画面取得" : "画面変化（遷移候補）"))
      fingerprint = next
      lastChange = time
    }
  }
  func finish(_ duration: Double) async -> Bool {
    let (writer, input) = queue.sync { (jpeg?.writer ?? self.writer, jpeg?.input ?? self.input) }
    let valid = queue.sync {
      paused = true
      guard lastTime >= 0 else {
        writer.cancelWriting()
        return false
      }
      writer.endSession(
        atSourceTime: CMTime(seconds: max(duration, lastTime + 0.01), preferredTimescale: 60000))
      input.markAsFinished()
      return true
    }
    guard valid else { return false }
    await writer.finishWriting()
    guard writer.status == .completed else { return false }
    if jpeg != nil {
      do {
        if fs.fileExists(atPath: session.movie.path) { try fs.removeItem(at: session.movie) }
        try fs.moveItem(at: writer.outputURL, to: session.movie)
      } catch { return false }
    }
    return true
  }
}

@MainActor final class DebugCapture {
  let session = Session(dir: URL(fileURLWithPath: fs.currentDirectoryPath))
  var recorder: Recorder?
  var movie: MovieSink?
  var stream: SCStream?
  var monitor: Any?
  var stopped = false
  var paused = false
  var lastScroll = -1.0
  var run: DebugRun!
  var startTime = 0.0
  var now: Double { max(0, Recorder.now - startTime) }

  // Window server order is front to back. Reject a click when the target
  // cannot be established, including clicks through overlapping windows.
  func observe(_ event: NSEvent) {
    guard !paused, !stopped, let movie else { return }
    let t = now
    let scroll = event.type == .scrollWheel
    if scroll && t - lastScroll < 0.25 { return }
    if scroll { lastScroll = t }
    let point = event.locationInWindow
    let p = CGPoint(x: point.x, y: CGDisplayBounds(CGMainDisplayID()).height - point.y)
    guard
      let rows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]
    else { return }
    guard let rect = Self.hit(p, rows: rows, target: run.target) else { return }
    let kind: String
    if scroll {
      if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
        kind = event.scrollingDeltaX < 0 ? "横スクロール −" : "横スクロール ＋"
      } else {
        kind = event.scrollingDeltaY < 0 ? "スクロール −" : "スクロール ＋"
      }
    } else {
      kind = event.type == .rightMouseDown ? "右クリック" : "クリック"
    }
    let action = DebugEvent(
      t, kind, x: (p.x - rect.minX) / rect.width, y: (p.y - rect.minY) / rect.height)
    movie.queue.async { movie.record(action) }
  }

  static func hit(_ p: CGPoint, rows: [[String: Any]], target: DebugTarget) -> CGRect? {
    for row in rows {
      guard let data = row[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: data)
      else { return nil }
      guard rect.contains(p), (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
      guard row[kCGWindowNumber as String] as? UInt32 == target.id,
        row[kCGWindowOwnerPID as String] as? Int32 == target.pid
      else { return nil }
      return rect
    }
    return nil
  }
  func start() async throws {
    run = try JSONDecoder().decode(DebugRun.self, from: Data(contentsOf: session.runInfo))
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: true)
    guard
      let window = content.windows.first(where: {
        $0.windowID == run.target.id && $0.owningApplication?.processID == run.target.pid
          && $0.owningApplication?.bundleIdentifier == run.target.bundle
      })
    else { throw Problem("対象が見つかりません。") }
    let config = SCStreamConfiguration()
    let factor = min(1.5, 1600 / max(1, window.frame.width), 1000 / max(1, window.frame.height))
    config.width = max(2, Int(window.frame.width * factor) / 2 * 2)
    config.height = max(2, Int(window.frame.height * factor) / 2 * 2)
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
    config.queueDepth = 4
    config.showsCursor = false
    config.capturesAudio = false
    config.ignoreShadowsSingleWindow = true
    let r = Recorder(
      session: session, onClip: { _ in },
      onFailure: { [weak self] _ in
        Task { @MainActor in await self?.stop("マイク記録の中断") }
      }, onLevel: { _, _ in })
    recorder = r
    try await r.begin(teams: false, microphone: true)
    startTime = r.origin
    let sink = try MovieSink(session, origin: startTime, width: config.width, height: config.height)
    movie = sink
    sink.onFailure = { [weak self] in Task { @MainActor in await self?.stop("画面記録の中断") } }
    let capture = SCStream(
      filter: SCContentFilter(desktopIndependentWindow: window), configuration: config,
      delegate: sink)
    stream = capture
    try capture.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
    try await capture.startCapture()
    guard !stopped else { return }
    monitor = NSEvent.addGlobalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .scrollWheel,
    ]) {
      [weak self] event in self?.observe(event)
    }
    // Never report recording as ready without at least one video frame.
    for _ in 0..<50 {
      if stopped { return }
      if sink.queue.sync(execute: { sink.lastTime >= 0 }) { break }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    guard sink.queue.sync(execute: { sink.lastTime >= 0 }) else { throw Problem("画面フレームがありません。") }
    if monitor == nil { run.warnings.append("操作イベントを取得できません。") }
    try put(String(startTime), session.dir.appendingPathComponent("origin"))
    try put("ready", session.dir.appendingPathComponent("ready"))
    DispatchQueue.global().async { [weak self] in
      while let line = readLine() {
        if line == "stop" { break }
        DispatchQueue.main.async { self?.pause(line == "pause") }
      }
      Task { @MainActor in await self?.stop(nil) }
    }
  }
  func pause(_ value: Bool) {
    guard !stopped, value != paused, let movie else { return }
    paused = value
    do {
      try recorder?.setPaused(value)
      let t = now
      movie.queue.sync {
        movie.paused = value
        movie.record(DebugEvent(t, value ? "停止中" : "再開"))
      }
      try put(value ? "paused" : "ready", session.dir.appendingPathComponent("ready"))
    } catch { Task { await stop("一時停止の切り替え失敗") } }
  }
  func stop(_ warning: String?) async {
    guard !stopped else { return }
    stopped = true
    if let monitor { NSEvent.removeMonitor(monitor) }
    guard run != nil else { exit(2) }
    let end = startTime > 0 ? now : 0
    run.duration = end
    if let warning { run.warnings.append(warning) }
    movie?.queue.sync { movie?.paused = true }
    do { try await recorder?.finish() } catch { run.warnings.append("音声の保存失敗") }
    try? await stream?.stopCapture()
    if let movie, await movie.finish(end) {
      if movie.jpeg != nil { run.warnings.append("JPEG動画で保存しました。ファイル容量をご確認ください。") }
      if movie.dropped > 0 { run.warnings.append("動画フレーム欠落 \(movie.dropped)件") }
    } else {
      run.warnings.append("動画を保存できませんでした。")
      run.video = ""
    }
    do { try session.writeDebug(run!, to: session.runInfo) } catch { exit(3) }
    exit(warning == nil ? 0 : 1)
  }
}

#if !DEBUG_FIXTURES
  @main struct CaptureMain {
    @MainActor static func main() {
      guard CommandLine.arguments == [CommandLine.arguments[0], "--record-window"],
        isatty(STDIN_FILENO) == 0
      else { exit(2) }
      _ = NSApplication.shared
      NSApp.setActivationPolicy(.prohibited)
      let capture = DebugCapture()
      Task { @MainActor in
        do { try await capture.start() } catch { await capture.stop("開始失敗。対象と画面・マイクの許可を確認してください。") }
      }
      withExtendedLifetime(capture) { NSApp.run() }
    }
  }

#endif
