import AVFoundation
import Foundation
import ScreenCaptureKit

final class TrackWriter {
  let track: Track, session: Session
  let finished: (Clip) -> Void
  private var file: AVAudioFile?
  private var start = 0.0, peak: Float = 0
  private var name = ""
  private var activity = SpeechActivity()
  init(_ track: Track, _ session: Session, _ finished: @escaping (Clip) -> Void) {
    self.track = track
    self.session = session
    self.finished = finished
  }
  @discardableResult func write(_ pcm: AVAudioPCMBuffer, at time: Double) throws -> Float {
    let f = pcm.format
    if let file {
      let next = start + Double(file.length) / file.fileFormat.sampleRate
      if !f.isEqual(file.processingFormat) || abs(time - next) > 0.15
        || Double(file.length) + Double(pcm.frameLength) > 12 * f.sampleRate
      {
        try flush()
      }
    }
    if file == nil {
      name =
        String(format: "%@-%010d-", track.rawValue, Int64(max(0, time) * 1000))
        + UUID().uuidString.prefix(5) + ".caf"
      var settings = f.settings
      settings[AVLinearPCMIsNonInterleaved] = false
      file = try AVAudioFile(
        forWriting: session.dir.appendingPathComponent(name), settings: settings,
        commonFormat: f.commonFormat, interleaved: f.isInterleaved)
      start = max(0, time)
      peak = 0
    }
    guard let file else { throw Problem("録音ファイルを開けませんでした。") }
    // Store the complete input first. Activity only controls when we close a
    // file, never which samples we keep or either track's clock.
    try file.write(from: pcm)
    let current = activity.consume(pcm)
    peak = max(peak, current)
    if activity.atPause || Double(file.length) >= 12 * f.sampleRate {
      try flush()
    }
    return current
  }
  func flush() throws {
    guard let output = file else { return }
    let format = output.fileFormat
    let segment = Clip(
      file: name, track: track, start: start, duration: Double(output.length) / format.sampleRate,
      hz: format.sampleRate, channels: Int(format.channelCount), peak: peak)
    output.close()
    file = nil
    activity = SpeechActivity()
    if segment.duration > 0 {
      try append(segment, session.index)
      finished(segment)
    }
  }
}
final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate,
  AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable
{
  let queue = DispatchQueue(label: "readalong.samples", qos: .userInitiated)
  var stream: SCStream?
  private var microphoneSession: AVCaptureSession?
  private var errorObserver: NSObjectProtocol?
  private var selected = Set<Track>()
  let writers: [Track: TrackWriter]
  let onFailure: (String) -> Void, onLevel: (Track, Float) -> Void
  private var accepting = false
  private(set) var origin = 0.0
  private var lastMeter = [Track: Double]()
  private var peaks = [Track: Float]()
  init(
    session: Session, onClip: @escaping (Clip) -> Void, onFailure: @escaping (String) -> Void,
    onLevel: @escaping (Track, Float) -> Void
  ) {
    writers = [
      .mic: TrackWriter(.mic, session, onClip), .teams: TrackWriter(.teams, session, onClip),
    ]
    self.onFailure = onFailure
    self.onLevel = onLevel
  }
  static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
  static func inputs(teams: Bool, microphone: Bool) throws -> Set<Track> {
    var tracks = Set<Track>()
    if teams { tracks.insert(.teams) }
    if microphone { tracks.insert(.mic) }
    guard !tracks.isEmpty else { throw Problem("記録する音声を選んでください。") }
    return tracks
  }
  func arm(_ tracks: Set<Track>) {
    queue.sync {
      selected = tracks
      origin = Self.now
      accepting = true
    }
  }
  func begin(teams: Bool, microphone: Bool) async throws {
    let tracks = try Self.inputs(teams: teams, microphone: microphone)
    if tracks.contains(.mic) {
      let permission = await AVCaptureDevice.requestAccess(for: .audio)
      guard permission else { throw Problem("マイクの許可がありません。システム設定で許可するか、マイクをオフにしてください。") }
    }
    // No discovery of displays or applications and no system audio permission
    // request when the only input is the Mac's default microphone.
    if !tracks.contains(.teams) {
      try startMicrophone()
      return
    }
    let content = try await SCShareableContent.excludingDesktopWindows(
      true, onScreenWindowsOnly: false)
    let applications = content.applications.filter {
      ["com.microsoft.teams2", "com.microsoft.teams"].contains($0.bundleIdentifier)
    }
    guard let display = content.displays.first, !applications.isEmpty else {
      throw Problem("Teams デスクトップ版が見つかりません。Teams を開いてください。")
    }
    let filter = SCContentFilter(display: display, including: applications, exceptingWindows: [])
    let config = SCStreamConfiguration()
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
    config.capturesAudio = true
    config.sampleRate = 48000
    config.channelCount = 2
    config.excludesCurrentProcessAudio = true
    config.captureMicrophone = microphone
    let target = SCStream(filter: filter, configuration: config, delegate: self)
    try target.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    if microphone { try target.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue) }
    stream = target
    arm(tracks)
    do { try await target.startCapture() } catch {
      queue.sync { self.accepting = false }
      stream = nil
      throw error
    }
  }
  // Called by the nonisolated async lifecycle, off the main actor. Session
  // start/stop can block and must not run on the sample delegate's queue.
  private func startMicrophone() throws {
    guard let device = AVCaptureDevice.default(for: .audio) else {
      throw Problem("既定のマイクが見つかりません。Mac のサウンドの入力設定を確認してください。")
    }
    let session = AVCaptureSession()
    let input = try AVCaptureDeviceInput(device: device)
    guard session.canAddInput(input) else { throw Problem("マイクを入力に設定できません。") }
    session.addInput(input)
    let output = AVCaptureAudioDataOutput()
    output.audioSettings = [
      AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
    guard session.canAddOutput(output) else { throw Problem("マイク音声の出力を準備できません。") }
    session.addOutput(output)
    output.setSampleBufferDelegate(self, queue: queue)
    microphoneSession = session
    errorObserver = NotificationCenter.default.addObserver(
      forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil
    ) { [weak self] event in
      let message = (event.userInfo?[AVCaptureSessionErrorKey] as? Error)?.localizedDescription
      self?.queue.async { [weak self] in
        guard let self, self.selected.contains(.mic) else { return }
        self.accepting = false
        self.onFailure(message ?? "マイクの記録が中断されました。")
      }
    }
    arm([.mic])
    session.startRunning()
    guard session.isRunning else {
      stopMicrophone()
      throw Problem("マイクの記録を開始できませんでした。入力機器を確認してください。")
    }
  }
  private func stopMicrophone() {
    guard let session = microphoneSession else { return }
    queue.sync {
      accepting = false
      selected.removeAll()
    }
    if let observer = errorObserver { NotificationCenter.default.removeObserver(observer) }
    errorObserver = nil
    for case let output as AVCaptureAudioDataOutput in session.outputs {
      output.setSampleBufferDelegate(nil, queue: nil)
    }
    session.stopRunning()
    microphoneSession = nil
  }
  func setPaused(_ pause: Bool) throws {
    try queue.sync {
      accepting = !pause
      if pause { try flushAll() }
    }
  }
  private func flushAll() throws {
    var issue: Error?
    for w in writers.values { do { try w.flush() } catch { issue = error } }
    if let issue { throw issue }
  }
  func finish() async throws {
    queue.sync { self.accepting = false }
    stopMicrophone()
    var failure: Error?
    if let current = stream {
      do { try await current.stopCapture() } catch { failure = error }
    }
    stream = nil
    try queue.sync { try self.flushAll() }
    if let failure { throw failure }
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    queue.async { [self] in
      if accepting {
        accepting = false
        onFailure(error.localizedDescription)
      } else if self.stream != nil {
        onFailure(error.localizedDescription)
      }
    }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .audio || type == .microphone else { return }
    receive(sample, track: type == .microphone ? .mic : .teams)
  }
  func captureOutput(
    _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    receive(sampleBuffer, track: .mic)
  }
  private func receive(_ sample: CMSampleBuffer, track: Track) {
    guard accepting, selected.contains(track), sample.isValid, sample.numSamples > 0,
      let desc = sample.formatDescription,
      let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
      let format = AVAudioFormat(streamDescription: asbd),
      let pcm = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples))
    else { return }
    pcm.frameLength = pcm.frameCapacity
    let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sample, at: 0, frameCount: Int32(sample.numSamples), into: pcm.mutableAudioBufferList)
    guard status == noErr else {
      accepting = false
      onFailure("音声バッファの変換エラー \(status)")
      return
    }
    let now = Self.now
    let pts = sample.presentationTimeStamp.seconds
    let t = ((pts.isFinite && abs(pts - now) < 10) ? pts : now) - origin
    store(pcm, track: track, at: max(0, t))
  }
  func store(_ pcm: AVAudioPCMBuffer, track: Track, at t: Double) {
    guard accepting, selected.contains(track) else { return }
    do {
      // Peak-hold across all input buffers since the previous UI update.
      let current = try writers[track]?.write(pcm, at: t) ?? 0
      peaks[track] = max(peaks[track] ?? 0, current)
      if t - (lastMeter[track] ?? -1) >= 0.12 {
        lastMeter[track] = t
        onLevel(track, peaks[track] ?? 0)
        peaks[track] = 0
      }
    } catch {
      accepting = false
      onFailure(error.localizedDescription)
    }
  }
}

// Feed a fixture into both inputs without opening devices. The same selection
// gate and writers used for live data must reject every unselected track.
extension Recorder {
  static func checkSelection(_ buffer: AVAudioPCMBuffer, in session: Session, opt: Options) throws
    -> [Clip]
  {
    let inputs = try inputs(teams: opt.teams, microphone: opt.microphone)
    var clips = [Clip]()
    var failure: String?
    let recorder = Recorder(
      session: session, onClip: { clips.append($0) },
      onFailure: { failure = $0 }, onLevel: { _, _ in })
    recorder.arm(inputs)
    recorder.queue.sync {
      for track in Track.allCases { recorder.store(buffer, track: track, at: 0) }
    }
    try recorder.setPaused(true)
    if let failure { throw Problem(failure) }
    let stored: [Clip] = try readRows(session.index)
    let names = try fs.contentsOfDirectory(atPath: session.dir.path).filter { $0.hasSuffix(".caf") }
    guard clips.count == stored.count, Set(stored.map(\.track)) == inputs,
      names.count == stored.count, Set(names) == Set(stored.map(\.file))
    else {
      throw Problem("選んだ入力と保存したトラックが一致しません。")
    }
    return stored
  }

  enum SpeechSample {
    case japanese, english, englishFallback, modelOnly

    var label: String {
      switch self {
      case .japanese: return "ローカル認識 OK · 日本語"
      case .english: return "ローカル認識 OK · 英語"
      case .englishFallback: return "英語で認識 OK（日本語の合成音声を利用できません）"
      case .modelOnly: return "モデル動作 OK（試験音声を作れず、音声認識の精度は未確認）"
      }
    }

    func matches(_ text: String) -> Bool {
      let words = text.filter { !$0.isWhitespace && !$0.isPunctuation }
      switch self {
      case .japanese:
        let keywords = ["今日", "会議", "来月", "体験", "相談", "参加", "何人", "かいぎ", "さんか"]
        return keywords.filter { words.contains($0) }.count >= 2
      case .english, .englishFallback: return words.lowercased().contains("country")
      case .modelOnly: return true
      }
    }

    static func fallback(japaneseOnly: Bool, wantsJapanese: Bool, hasEnglish: Bool) -> Self {
      guard !japaneseOnly, hasEnglish else { return .modelOnly }
      return wantsJapanese ? .englishFallback : .english
    }

    // Speech synthesis can be unavailable or produce an empty AIFF on some Macs.
    // Only the fixed test phrase is passed to the offline voice.
    static func fixture(in dir: URL, opt: Options) throws -> (Self, AVAudioPCMBuffer) {
      func read(_ url: URL) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url)
        guard file.length >= Int64(file.processingFormat.sampleRate),
          file.length < Int64(file.processingFormat.sampleRate * 30),
          let pcm = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw Problem("サンプル音声の長さを確認してください。") }
        try file.read(into: pcm)
        var activity = SpeechActivity()
        guard activity.consume(pcm) > 0.001 else { throw Problem("サンプル音声が無音です。") }
        return pcm
      }
      let wantsJapanese = opt.japaneseOnly || opt.language != "en"
      if wantsJapanese {
        let speech = dir.appendingPathComponent("test-ja.aiff")
        let args = [
          "-p", "(version 1)(allow default)(deny network*)", "/usr/bin/say", "-v", "Kyoko",
          "-o", speech.path, "今日の会議では、来月の体験会について相談します。参加できるのは何人ですか。",
        ]
        if (try? Child().run("/usr/bin/sandbox-exec", args, cwd: dir, seconds: 15, local: true))
          != nil,
          let pcm = try? read(speech)
        {
          return (.japanese, pcm)
        }
      }
      let english = URL(fileURLWithPath: "/opt/homebrew/share/whisper-cpp/jfk.wav")
      let fallback = Self.fallback(
        japaneseOnly: opt.japaneseOnly, wantsJapanese: wantsJapanese,
        hasEnglish: fs.isReadableFile(atPath: english.path))
      if fallback != .modelOnly, let pcm = try? read(english) { return (fallback, pcm) }
      // A local test tone exercises the actual decoder without claiming speech accuracy.
      return (.modelOnly, try tone())
    }

    static func tone() throws -> AVAudioPCMBuffer {
      guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000),
        let channel = pcm.floatChannelData?[0]
      else {
        throw Problem("モデルテスト用の信号を準備できません。")
      }
      pcm.frameLength = 16000
      for i in 0..<16000 { channel[i] = 0.06 * Float(sin(Double(i) * 2 * .pi * 440 / 16000)) }
      return pcm
    }
  }

  static func checkSpeech(_ opt: Options) throws -> String {
    let temp = fs.temporaryDirectory.appendingPathComponent("Readalong-Sample-" + UUID().uuidString)
    try privateFolder(temp)
    defer { try? fs.removeItem(at: temp) }
    let (probe, buffer) = try SpeechSample.fixture(in: temp, opt: opt)
    var config = opt
    config.vocabulary = ""
    if probe == .englishFallback || probe == .english { config.language = "en" }
    if opt.japaneseOnly { config.language = "ja" }
    let session = Session(dir: temp)
    let clips = try checkSelection(buffer, in: session, opt: config)
    guard let sample = clips.first else { throw Problem("音声サンプルを保存できませんでした。") }
    let engine = Resident()
    defer { engine.shutdown() }
    var times: [String] = []
    var backend = ""
    for _ in 0..<2 {
      let start = Recorder.now
      var turns: [Utterance] = []
      backend = ""
      for clip in clips where clip.track == sample.track {
        let batch = try Transcriber.process(
          clip, session: session, opt: config, child: Child(), engine: engine)
        if batch.backend != "無音" { backend = batch.backend }
        turns += batch.turns
      }
      times.append(String(format: "%.1f 秒", Recorder.now - start))
      guard !backend.isEmpty, turns.allSatisfy({ $0.track == sample.track }),
        probe.matches(turns.map(\.text).joined())
      else { throw Problem("サンプルから期待した言葉を認識できませんでした。") }
    }
    let duration = String(format: "%.1f秒", Double(buffer.frameLength) / buffer.format.sampleRate)
    return
      "\(probe.label) · \(duration) · \(opt.inputName) · \(backend) · 初回 \(times[0]) ／ 2回目 \(times[1])"
  }
}

struct WhisperResult: Decodable {
  struct Part: Decodable {
    struct Span: Decodable {
      var from: Int
      var to: Int
    }
    var offsets: Span
    var text: String
  }
  var transcription: [Part]
  func turns(clip: Clip) -> [Utterance] {
    transcription.compactMap { part in
      let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let start = min(clip.duration, max(0, Double(part.offsets.from) / 1000))
      let stop = min(clip.duration, max(start, Double(part.offsets.to) / 1000))
      guard !text.isEmpty, !["[BLANK_AUDIO]", "[無音]", "[音楽]"].contains(text), start < clip.duration
      else { return nil }
      return Utterance(
        at: clip.start + start, until: clip.start + stop, track: clip.track, text: text)
    }
  }
}
enum Transcriber {
  static func wave(_ original: URL, _ path: URL) throws {
    try wave([original], path)
  }
  static func wave(_ originals: [URL], _ path: URL) throws {
    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)
    else { throw Problem("WAV 形式を準備できません。") }
    let file = try AVAudioFile(
      forWriting: path, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    defer { file.close() }
    for original in originals { try convert(original, into: file, target: format) }
  }
  private static func convert(_ original: URL, into file: AVAudioFile, target: AVAudioFormat) throws {
    let input = try AVAudioFile(forReading: original)
    let src = input.processingFormat
    guard input.length > 0, input.length < Int64(src.sampleRate * 30),
      let buffer = AVAudioPCMBuffer(pcmFormat: src, frameCapacity: AVAudioFrameCount(input.length)),
      let converter = AVAudioConverter(from: src, to: target),
      let out = AVAudioPCMBuffer(
        pcmFormat: target,
        frameCapacity: AVAudioFrameCount(ceil(Double(input.length) * 16000 / src.sampleRate)) + 512)
    else { throw Problem("WAV 変換を準備できません。") }
    try input.read(into: buffer)
    var provided = false
    var error: NSError?
    let status = converter.convert(to: out, error: &error) { _, flag in
      if provided {
        flag.pointee = .endOfStream
        return nil
      }
      flag.pointee = .haveData
      provided = true
      return buffer
    }
    if let error { throw error }
    guard status != .error, out.frameLength > 0 else { throw Problem("音声のリサンプルに失敗しました。") }
    try file.write(from: out)
  }
  struct Batch {
    let turns: [Utterance]
    let backend: String
    var rejected: [Utterance] = []
    var filtered: Int { rejected.count }
  }
  static func process(_ clip: Clip, session: Session, opt: Options, child: Child, engine: Resident,
    parts: [Clip] = [])
    throws -> Batch
  {
    let quiet = Batch(turns: [], backend: "無音")
    guard clip.peak > 0, clip.duration >= 0.25 else { return quiet }
    guard opt.audioValid else { throw Problem("whisper-cli またはローカルモデルが見つかりません。") }
    let dir = fs.temporaryDirectory.appendingPathComponent("Readalong-" + UUID().uuidString)
    try privateFolder(dir)
    defer { try? fs.removeItem(at: dir) }
    let input = dir.appendingPathComponent("speech.wav")
    try wave((parts.isEmpty ? [clip] : parts).map { session.dir.appendingPathComponent($0.file) }, input)
    let gate = try SpeechGate.inspect(input)
    if gate.isQuiet { return quiet }
    if child.isCancelled { throw CancellationError() }
    var config = opt
    config.vocabulary = String(
      opt.vocabulary.split(whereSeparator: { $0.isWhitespace || $0 == "\0" })
        .joined(separator: " ").prefix(200))
    func batch(_ result: WhisperResult, _ backend: String) -> Batch {
      let raw = result.turns(clip: clip)
      let turns = gate.filter(raw)
      return Batch(turns: turns, backend: backend, rejected: raw.filter { t in !turns.contains { $0.id == t.id } })
    }
    do {
      let result = try engine.recognize(wav: input, opt: config, child: child)
      return batch(result, engine.status)
    } catch {
      if child.isCancelled || error is CancellationError { throw CancellationError() }
    }
    // The fallback uses the same network restriction, even on CPU.
    let args =
      [
        "-m", opt.model, "-l", opt.language, "-np", "-oj", "-of", "segments", "-f", input.path,
        "-t", "6", "-bs", "1", "-bo", "1", "-nf",
      ] + (config.vocabulary.isEmpty ? [] : ["--prompt", config.vocabulary])
    func decode(cpu: Bool) throws -> Batch {
      let profile = "(version 1)(allow default)(deny network*)"
      _ = try child.run(
        "/usr/bin/sandbox-exec", ["-p", profile, opt.whisper] + args + (cpu ? ["-ng"] : []),
        cwd: dir, seconds: 150, local: true)
      let result = try JSONDecoder().decode(
        WhisperResult.self, from: Data(contentsOf: dir.appendingPathComponent("segments.json")))
      return batch(result, cpu ? "CLI · CPU" : "CLI · 自動")
    }
    do { return try decode(cpu: opt.cpu) } catch {
      guard !opt.cpu, !child.isCancelled, !(error is CancellationError) else { throw error }
      return try decode(cpu: true)
    }
  }
}

// Only refine adjacent speech on the same input. Never add a second set of events to the AI queue.
struct SpeechWindow {
  var parts = [Clip]()
  var originals = [Utterance]()
  var combined: Clip {
    var clip = parts[0]
    clip.duration = parts.last!.start + parts.last!.duration - clip.start
    return clip
  }
}

struct RefinementQueue {
  private var open = [Track: SpeechWindow]()
  var ready = [SpeechWindow]()
  mutating func flush(_ track: Track) {
    if let window = open.removeValue(forKey: track), window.parts.count > 1 {
      ready.append(window)
    }
  }
  mutating func add(_ clip: Clip, _ turns: [Utterance]) {
    guard !turns.isEmpty else { flush(clip.track); return }
    if let window = open[clip.track], let last = window.parts.last,
      abs(last.start + last.duration - clip.start) > 0.15 ||
      clip.start + clip.duration - window.parts[0].start > 26 {
      flush(clip.track)
    }
    var window = open[clip.track] ?? SpeechWindow()
    window.parts.append(clip)
    window.originals += turns
    open[clip.track] = window
    if window.combined.duration >= 15 { flush(clip.track) }
  }
}
