import AVFoundation
import Foundation

enum DebugChecks {
  @MainActor static func run(in root: URL) async throws {
    let session = try Session.make(in: root)
    let target = DebugTarget(id: 55, pid: 1, app: "Fixture", bundle: "test", version: "1.0")
    let rect = CGRect(x: 10, y: 15, width: 400, height: 300)
    let row: [String: Any] = [
      kCGWindowBounds as String: rect.dictionaryRepresentation,
      kCGWindowNumber as String: target.id, kCGWindowOwnerPID as String: target.pid,
    ]
    var cover = row
    cover[kCGWindowNumber as String] = UInt32(99)
    let p = CGPoint(x: 15, y: 30)
    precondition(DebugCapture.hit(p, rows: [row, cover], target: target) == rect)
    precondition(DebugCapture.hit(p, rows: [cover, row], target: target) == nil)
    precondition(DebugCapture.hit(.zero, rows: [row], target: target) == nil)
    let run = DebugRun(id: UUID(), target: target, duration: 12)
    try session.writeDebug(run, to: session.runInfo)
    let movie = try MovieSink(session, origin: 0, width: 320, height: 180)
    for n in 0..<12 {
      var image: CVPixelBuffer?
      guard CVPixelBufferCreate(nil, 320, 180, kCVPixelFormatType_32BGRA, nil, &image) == 0,
        let image
      else { preconditionFailure() }
      CVPixelBufferLockBaseAddress(image, [])
      memset(
        CVPixelBufferGetBaseAddress(image), n < 6 ? 40 : 200,
        CVPixelBufferGetBytesPerRow(image) * 180)
      CVPixelBufferUnlockBaseAddress(image, [])
      movie.queue.sync {
        movie.paused = (3...4).contains(n)
        movie.frame(image, at: Double(n))
        if n == 2 { movie.record(DebugEvent(2, "クリック", x: 0.2, y: 0.8)) }
        if n == 3 { movie.record(DebugEvent(3, "停止中")) }
        if n == 5 { movie.record(DebugEvent(5, "再開")) }
        if n == 6 { movie.record(DebugEvent(6, "クリック", x: 0.6, y: 0.4)) }
      }
      try await Task.sleep(nanoseconds: 30_000_000)
    }
    let complete = await movie.finish(12)
    precondition(complete, String(describing: movie.jpeg?.writer.error ?? movie.writer.error))
    let events: [DebugEvent] = try readRows(session.operations)
    precondition(events.filter { $0.kind.contains("遷移候補") }.count == 1)
    let asset = AVURLAsset(url: session.movie)
    let duration = try await asset.load(.duration)
    precondition(abs(duration.seconds - 12) < 0.1)
    let inputs = ["時間が進まない", "時間が進まない。", "訂正、更新されない", "さっきのは撤回します", "文字が見づらい", "文字を大きくしてほしい"]
    let turns = inputs.enumerated().map { n, text in
      Utterance(at: Double(n + 6) + 0.2, until: Double(n + 6) + 0.8, track: .mic, text: text)
    }
    var report = DebugReport(run: run, turns: turns, events: events)
    try report.local()
    precondition(report.issues.count == 3 && report.issues[0].history.count == 4)
    precondition(report.issues[0].current.status == .withdrawn)
    precondition(
      report.issues[1].current.category == .ux && report.issues[2].current.category == .request)
    let first = report.issues[0].evidence[0]
    precondition(
      first.start == 5 && first.end == 12 && first.events.filter { $0.x != nil }.count == 1)
    let early = report.evidence(Utterance(at: 1, until: 2, track: .mic, text: "初期"))
    precondition(early.start == 0 && early.end == 3)
    try report.export(session)
    for t in turns { try append(t, session.transcript) }
    let controller = DebugController()
    controller.restore(session.dir)
    precondition(controller.issue?.id == report.issues[0].id && controller.report?.turns.count == 6)
    let handoff = try String(
      contentsOf: session.dir.appendingPathComponent("HANDOFF.md"), encoding: .utf8)
    precondition(handoff.contains("issues/DBG-001.md") && !handoff.contains(root.path))
    var invalid = report.issues[0].current
    invalid.speech = [99]
    do {
      try report.apply(invalid)
      preconditionFailure()
    } catch {}
    var opt = Options()
    let cli = root.appendingPathComponent("fixture-debug")
    opt.claude = cli.path
    try put(
      """
      #!/bin/sh
      request=$(cat)
      case "$request" in *"screen.mov"*|*"Fixture"*|*"クリック"*) exit 9 ;; esac
      case "$request" in *"時間が進まない"*) ;; *) exit 10 ;; esac
      echo '{"changes":[{"issue":1,"title":"時間","category":"不具合","status":"未確認","actual":"停止","expected":"進む","acceptance":"時間の更新","unknown":"再現条件","speech":[0,1],"steps":["開始"]}]}'
      """, cli)
    try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    var generated = DebugReport(run: run, turns: turns, events: events)
    try generated.analyze(opt: opt, child: Child())
    precondition(generated.issues.count == 1 && generated.issues[0].evidence.count == 2)
    let final = try await DebugProcessing.organize(
      session, run: run, turns: turns, events: events,
      options: opt, ai: true, child: Child())
    guard let frame = final.issues[0].evidence[0].image,
      fs.fileExists(atPath: session.dir.appendingPathComponent(frame).path)
    else {
      throw Problem("映像から発言時の画面を抽出できません。")
    }
    let repeated = ["タイマーが進まない", "文字が見づらい", "まだタイマーが進まない", "さっきのは撤回します"].enumerated().map {
      n, text in
      Utterance(at: Double(6 + n), until: Double(7 + n), track: .mic, text: text)
    }
    var merged = DebugReport(run: run, turns: repeated, events: events)
    try merged.local()
    precondition(merged.issues.count == 2 && merged.issues[0].current.status == .withdrawn)
    precondition(merged.issues[1].current.status == .open)
    print(
      "PASS: target and overlap filtering, JPEG or H.264 evidence image, cross-topic correction")
    print(
      "PASS: synthetic movie, pause boundaries, speech-only AI, revisions, withdrawal, evidence and archive"
    )
  }
}
