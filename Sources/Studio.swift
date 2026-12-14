import Foundation
import SwiftUI

@MainActor final class Studio: ObservableObject {
  enum State { case ready, starting, recording, paused, stopping, review, demo }
  @Published var state: State = .ready
  // Meter updates redraw the window faster than the tick interval. Keep the
  // clock with this session, including pauses and the final queue drain.
  private var clock: Task<Void, Never>?
  private func startClock() {
    guard clock == nil else { return }
    clock = Task { [weak self] in
      while true {
        do { try await Task.sleep(nanoseconds: 600_000_000) } catch { return }
        guard !Task.isCancelled, let self else { return }
        self.tick()
      }
    }
  }

  func enterRecording() {
    began = recorder?.origin ?? Recorder.now
    lastNoteAt = Date()
    state = .recording
    startClock()
  }

  @Published var opt = Options.read()
  private var meter = TokenMeter()
  var usage: TokenUsage { meter.snapshot }
  var budgetStop: String? {
    guard opt.tokenLimit > 0 else { return nil }
    let counts = usage
    if counts.total >= opt.tokenLimit { return "上限到達 · AI停止" }
    if counts.unknown { return "使用量不明 · AI停止" }
    return nil
  }
  var aiBusy: Bool { writing || checking || pinging || usage.pending > 0 }
  func setTokenLimit(_ limit: Int) {
    guard !aiBusy, limit >= 0 else { return }
    opt.tokenLimit = limit
    UserDefaults.standard.set(limit, forKey: "tokenLimit")
  }
  @Published var draft = MeetingContext()
  @Published private(set) var fixedContext: MeetingContext?
  var context: MeetingContext { fixedContext ?? draft }
  @Published var enabled = false
  @Published var liveChecks = true
  @Published var elapsed = 0.0
  @Published var session: Session?
  @Published var turns = [Utterance]() {
    didSet { refreshTranscript() }
  }
  private var refinements = RefinementQueue()
  private var revisions = [TranscriptRevision]()
  private var revisedTurns = [Utterance]()
  private func refreshTranscript() {
    revisedTurns = TranscriptRevision.apply(revisions, to: turns)
    paragraphs = Utterance.paragraphs(revisedTurns)
  }
  private(set) var paragraphs = [Utterance]()
  @Published var rejected = [Utterance]()
  private var chosen: Utterance?
  var selection: Utterance? {
    guard let selected else { return nil }
    return chosen?.id == selected ? chosen : turns.first { $0.id == selected }
  }
  private var preceding = ""
  private(set) var outline = MeetingOutline([])
  @Published var results = [Advice]() {
    didSet { outline = MeetingOutline(results) }
  }
  @Published var levels = [Track: Float]()
  @Published var selected: UUID?
  @Published var question = ""
  @Published var problem = ""
  @Published var aiError = ""
  @Published var pending = 0
  @Published var checking = false
  @Published var writing = false
  @Published var preparing = false
  @Published var snapshot: Snapshot?
  @Published var selectedTab = 0
  @Published var mini = false
  @Published var demoStep = 0
  @Published var debugBusy = false
  @Published var installingUpdate = false
  @Published var fetchingModel = false
  @Published var testing = false
  @Published var testResult = ""
  private var recorder: Recorder?
  private var began = 0.0
  private var clips = [Clip]()
  private var asr: Child?
  private var preparingChild: Child?
  private var reader: Child?, writer: Child?
  @Published var pinging = false
  @Published private(set) var recordedInputs = ""
  @Published private var responseState = "未確認"
  @Published private(set) var decisions = [Activity]()
  @Published private var checkResult = ""
  @Published private var noteResult = ""
  @Published private var asrResult = ""
  private var refining = false
  @Published private var currentClip: Clip?
  @Published private var queue = AssistQueue()
  private var automaticReader = false
  private let engine = Resident()
  private var startedASR = Date()
  private var ping: Child?
  private var lastNoteAt = Date(), lastCheck = Date.distantPast
  private var noteRetry = Date.distantPast, checkRetry = Date.distantPast
  private var failedNotes = 0, failedChecks = 0
  // Only turns recorded in the current consent window can enter automatic
  // requests. Late recognition and retries may deliver much older clips.
  private var scribeFrom = 0.0, assistFrom = 0.0
  private var assistIDs = Set<UUID>()
  private var memory = MeetingMemory()
  private var lastAutoSummary = ""
  private var consentStart: Double {
    if state == .review || state == .stopping { return .infinity }
    return isActive ? max(0, Recorder.now - began) : 0
  }
  private var autoNotes = Set<UUID>()
  private var consecutiveQuestions = 0
  private var asrFailures = 0
  var noteText: String { outline.text }
  var connectionStatus: String {
    if demo { return "デモ" }
    if !enabled { return "オフ" }
    if let budgetStop { return budgetStop }
    if preparing { return "資料を準備中" }
    if pinging { return "接続確認中" }
    if checking || writing { return "応答待ち" }
    return responseState
  }
  var asrStatus: String {
    if demo { return "デモ · サンプルを表示中" }
    if let clip = currentClip {
      let seconds = Int(max(0, Date().timeIntervalSince(startedASR)))
      let wait = clips.reduce(0.0) { $0 + $1.duration }
      let backlog = wait > 0 ? " · 待ち音声 \(stamp(wait))" : ""
      let mode = engine.status.isEmpty ? (activeOpt.cpu ? "CPU" : "自動") : engine.status
      return "\(mode) · \(clip.track.name) \(stamp(clip.start))〜 \(refining ? "再認識中" : "速報を認識中") \(seconds)秒\(backlog)"
    }
    if state == .recording && asrResult.isEmpty { return "最初の区切り待ち · 発話後の間または約12秒で認識" }
    if state == .paused && asrResult.isEmpty { return "一時停止中" }
    if state == .review && asrResult.isEmpty { return "保存済みの発言 \(turns.count)件" }
    return asrResult
  }
  var scribeStatus: String {
    if demo { return "デモ · ここまで要約で更新" }
    if !enabled { return "Claude Code オフ" }
    if let budgetStop { return budgetStop }
    if preparing { return "資料を準備中" }
    if writing { return "話題ごとに要約中" }
    if failedNotes > 0 { return noteResult }
    if opt.interval == 0 { return "手動のみ" + (noteResult.isEmpty ? "" : " · " + noteResult) }
    if autoNotes.isEmpty { return noteResult.isEmpty ? "新しい発言待ち" : noteResult }
    let remaining =
      state == .review && pending == 0
      ? 0 : max(0, Int(ceil(Double(opt.interval) - Date().timeIntervalSince(lastNoteAt))))
    return remaining > 0
      ? "未要約 \(autoNotes.count)件 · 次回まで \(remaining)秒" : "未要約 \(autoNotes.count)件 · 実行待ち"
  }
  var assistStatus: String {
    if demo { return "デモ · 回答例" }
    if !enabled { return "Claude Code オフ" }
    if let budgetStop { return budgetStop }
    if preparing { return "資料を準備中" }
    if checking {
      if !automaticReader { return "入力した質問を確認中" }
      return checkResult
    }
    if !liveChecks { return "自動オフ · 手動で質問できます" }
    if failedChecks > 0 { return checkResult }
    if queue.urgent > 0 { return "質問 \(queue.urgent)件 · 回答待ち" }
    if queue.pending > 0 { return "発言 \(queue.pending)件 · 照合待ち" }
    if !checkResult.isEmpty { return checkResult }
    return hasEvidence ? "質問や資料との食い違いを確認します" : "質問や未解決事項を待っています"
  }
  private func log(_ item: Activity) {
    guard let session else { return }
    if item.stage.hasPrefix("assist.") && item.result != "start" { decisions.append(item) }
    do { try append(item, session.dir.appendingPathComponent("events.jsonl")) } catch {
      problem = "処理ログを保存できませんでした。"
    }
  }
  private var hasEvidence: Bool {
    !context.folders.isEmpty
      || !context.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  func accept(_ added: [Utterance], clipStart: Double? = nil) {
    guard !added.isEmpty else { return }
    turns = (turns + added).sorted { $0.at < $1.at }
    guard enabled else { return }
    // A clip spanning a switch can include speech from before the switch.
    if let clipStart, clipStart < scribeFrom { return }
    autoNotes.formUnion(added.map(\.id))
    guard liveChecks else { return }
    if let clipStart, clipStart < assistFrom { return }
    assistIDs.formUnion(added.map(\.id))
    queue.add(added, includeReview: hasEvidence)
  }
  private var generation = UUID()
  private var health = [Track: Double]()
  private var activeOpt = Options()
  var isActive: Bool { state == .recording || state == .paused }
  var inTransition: Bool { state == .starting || state == .stopping }
  var locked: Bool {
    fetchingModel || installingUpdate || isActive || inTransition || pending > 0 || checking
      || writing || preparing
      || testing || pinging || finishingAI
  }
  private var finishingAI: Bool {
    guard state == .review, enabled, budgetStop == nil else { return false }
    return (opt.interval > 0 && !autoNotes.isEmpty && noteRetry != .distantFuture)
      || (liveChecks && queue.pending > 0 && checkRetry != .distantFuture)
  }
  func testSpeech() {
    guard !locked, state == .ready else { return }
    var config = opt
    config.vocabulary = ""
    testing = true
    testResult = ""
    Task {
      let result = await Task.detached(priority: .userInitiated) {
        Result { try Recorder.checkSpeech(config) }
      }.value
      testing = false
      switch result {
      case .success(let sample): testResult = sample
      case .failure(let error): testResult = "テスト失敗　" + error.localizedDescription
      }
    }
  }
  var demo: Bool { state == .demo }
  var latestNote: Advice? { results.last(where: { $0.kind == "summary" }) }
  var isAIReady: Bool { demo || (enabled && !preparing && budgetStop == nil && (opt.tokenLimit == 0 || !aiBusy)) }
  var timerLabel: String {
    switch state {
    case .ready: return "開始前"
    case .starting: return "準備中"
    case .recording: return "記録中"
    case .paused: return "一時停止中"
    case .stopping: return "保存中"
    case .review:
      if pending > 0 { return "文字起こし中" }
      return finishingAI || checking || writing ? "記録終了 · 整理中" : "記録終了"
    case .demo: return "デモ"
    }
  }
  var signalWarning: String? {
    guard state == .recording, elapsed > 10 else { return nil }
    let missing = Track.allCases.filter {
      activeOpt.includes($0) && elapsed - (health[$0] ?? 0) > 8
    }
    if missing.isEmpty { return nil }
    return missing.map(\.name).joined(separator: "・") + " の音声データが届いていません。入力とアクセス許可を確認してください。"
  }
  func tick() {
    if isActive {
      elapsed = max(0, Recorder.now - began)
      for track in Track.allCases where levels[track] != nil && elapsed - (health[track] ?? 0) > 2 {
        levels.removeValue(forKey: track)
      }
    } else if pending > 0 || (enabled && !autoNotes.isEmpty && opt.interval > 0) {
      objectWillChange.send()
    }
    guard isAIReady, !demo, !pinging, !checking, !writing,
      state == .recording || state == .review || state == .paused
    else { return }
    let now = Date()
    let drained = state == .review && pending == 0
    let check = liveChecks && queue.pending > 0 && now >= checkRetry
    let note =
      opt.interval > 0 && !autoNotes.isEmpty && now >= noteRetry
      && (drained || failedNotes > 0 || now.timeIntervalSince(lastNoteAt) >= Double(opt.interval))
    // Finish the final note before draining queued assistant reviews.
    if check && queue.urgent > 0 && (!note || (!drained && consecutiveQuestions < 2)) {
      request(scribe: false, automatic: true)
    } else if note {
      request(scribe: true, automatic: true)
    } else if check && (drained || now.timeIntervalSince(lastCheck) >= 12) {
      request(scribe: false, automatic: true)
    }
  }
  func setLiveChecks(_ yes: Bool) {
    guard liveChecks != yes else { return }
    liveChecks = yes
    if automaticReader {
      reader?.cancel()
      reader = nil
      checking = false
      automaticReader = false
    }
    preceding = ""
    queue = AssistQueue()
    lastCheck = .distantPast
    checkRetry = .distantPast
    failedChecks = 0
    checkResult = ""
    assistIDs.removeAll()
    assistFrom = consentStart
    if yes { memory = MeetingMemory() }
  }
  func testConnection() {
    guard isAIReady, !pinging, !demo, !inTransition else { return }
    let job = Child()
    let options = opt
    let usageMeter = meter
    ping = job
    pinging = true
    aiError = ""
    Task {
      let response = await Task.detached(priority: .userInitiated) {
        Result { try Advisor.ping(opt: options, child: job, meter: usageMeter) }
      }.value
      objectWillChange.send()
      guard ping === job else { return }
      pinging = false
      ping = nil
      switch response {
      case .success:
        responseState = "応答あり"
        log(Activity(stage: "ping", result: "ok"))
        if !noteResult.hasPrefix("保存失敗") {
          noteRetry = .distantPast
          failedNotes = 0
          if noteResult.contains("失敗") { noteResult = "" }
        }
        checkRetry = .distantPast
        failedChecks = 0
        if checkResult.contains("失敗") { checkResult = "" }
      case .failure(let error):
        responseState = "確認失敗"
        aiError = "接続テスト　" + error.localizedDescription
        log(Activity(stage: "ping", result: "error"))
      }
    }
  }
  func toggleAI(_ yes: Bool) {
    disconnect()
    aiError = ""
    guard yes, !demo else { return }
    if let issue = context.issue {
      aiError = issue
      return
    }
    guard fs.isExecutableFile(atPath: opt.claude) else {
      aiError = "Claude Code の実行ファイルを設定してください。"
      return
    }
    enabled = true
    scribeFrom = consentStart
    assistFrom = scribeFrom
    lastNoteAt = Date()
    guard !context.folders.isEmpty else { return }
    let job = Child()
    let paths = context.folders
    preparingChild = job
    preparing = true
    Task {
      let result = await Task.detached(priority: .utility) {
        Result { try Snapshot.prepare(paths, child: job) }
      }.value
      guard preparingChild === job else {
        if case .success(let snap) = result { try? fs.removeItem(at: snap.root) }
        return
      }
      preparingChild = nil
      preparing = false
      switch result {
      case .success(let snap): snapshot = snap
      case .failure(let error):
        enabled = false
        aiError = error.localizedDescription
      }
    }
  }
  func disconnect() {
    enabled = false
    ping?.cancel()
    pinging = false
    ping = nil
    responseState = "未確認"
    automaticReader = false
    assistIDs.removeAll()
    autoNotes.removeAll()
    memory = MeetingMemory()
    lastAutoSummary = ""
    consecutiveQuestions = 0
    preceding = ""
    queue = AssistQueue()
    lastCheck = .distantPast
    noteRetry = .distantPast
    checkRetry = .distantPast
    failedNotes = 0
    failedChecks = 0
    checkResult = ""
    noteResult = ""
    preparingChild?.cancel()
    preparingChild = nil
    preparing = false
    reader?.cancel()
    writer?.cancel()
    reader = nil
    writer = nil
    checking = false
    writing = false
    if let snap = snapshot { try? fs.removeItem(at: snap.root) }
    snapshot = nil
  }
  func clear() {
    guard !locked else { return }
    clock?.cancel()
    clock = nil
    disconnect()
    meter = TokenMeter()
    refinements = RefinementQueue()
    revisions = []
    turns = []
    rejected = []
    chosen = nil
    decisions = []
    results = []
    selected = nil
    session = nil
    fixedContext = nil
    question = ""
    demoStep = 0
    problem = ""
    aiError = ""
    state = .ready
    elapsed = 0
    levels = [:]
    health = [:]
    recordedInputs = ""
    asrResult = ""
    consecutiveQuestions = 0
    asrFailures = 0
    currentClip = nil
    engine.shutdown()
    lastNoteAt = Date()
    lastCheck = .distantPast
    selectedTab = 0
    generation = UUID()
  }
  func start() async {
    guard state == .ready, !locked else { return }
    guard opt.hasInput else {
      problem = opt.inputNotice
      return
    }
    if let issue = draft.issue {
      problem = issue
      return
    }
    opt.save()
    activeOpt = opt
    state = .starting
    problem = ""
    do {
      let folder = try Session.make()
      session = folder
      meter.attach(folder.dir)
      let token = generation
      let r = Recorder(
        session: folder,
        onClip: { [weak self] clip in
          DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { return }
            self.clips.append(clip)
            self.pump()
          }
        },
        onFailure: { [weak self] message in
          DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token else { return }
            self.problem = message
            if self.isActive { Task { await self.stop() } }
          }
        },
        onLevel: { [weak self] track, value in
          DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, self.state == .recording else { return }
            self.levels[track] = value
            self.health[track] = self.elapsed
          }
        })
      recorder = r
      try await r.begin(teams: activeOpt.teams, microphone: activeOpt.microphone)
      do { try folder.saveContext(draft) } catch {
        try? await r.finish()
        throw error
      }
      fixedContext = draft
      draft = MeetingContext()
      recordedInputs = activeOpt.inputName
      enterRecording()
      engine.prepare(opt: activeOpt)
    } catch {
      recorder = nil
      session = nil
      state = .ready
      problem = error.localizedDescription + "（アクセス許可を変更した場合はアプリを再起動してください）"
    }
  }
  func pause() {
    guard isActive else { return }
    let want = state == .recording
    do {
      try recorder?.setPaused(want)
      state = want ? .paused : .recording
      levels = [:]
    } catch {
      problem = error.localizedDescription
      Task { await stop() }
    }
  }
  func stop() async {
    guard isActive else { return }
    elapsed = max(0, Recorder.now - began)
    state = .stopping
    do { try await recorder?.finish() } catch { problem = error.localizedDescription }
    recorder = nil
    levels = [:]
    state = .review
    save()
    pump()
  }
  func save() {
    do { try session?.notes(revisedTurns, results) } catch { problem = error.localizedDescription }
  }
  private func pump() {
    if clips.isEmpty && (state == .review || state == .paused) {
      for track in Track.allCases { refinements.flush(track) }
    }
    pending = clips.count + refinements.ready.count + (asr == nil ? 0 : 1)
    if pending == 0 && state == .review {
      engine.shutdown()
      tick()
      return
    }
    guard let session, asr == nil, pending > 0 else { return }
    let window = clips.isEmpty ? refinements.ready.removeFirst() : nil
    let clip = window?.combined ?? clips.removeFirst()
    let job = Child()
    let opts = activeOpt
    let decoder = engine
    asr = job
    refining = window != nil
    currentClip = clip
    startedASR = Date()
    Task {
      let output = await Task.detached(priority: .userInitiated) {
        Result {
          try Transcriber.process(clip, session: session, opt: opts, child: job, engine: decoder, parts: window?.parts ?? [])
        }
      }.value
      guard asr === job else { return }
      asr = nil
      currentClip = nil
      let seconds = Date().timeIntervalSince(startedASR)
      if let window {
        var status = "kept"
        if case .success(let batch) = output,
          let revision = TranscriptRevision(window.originals, batch.turns) {
          do {
            try append(revision, session.revisions)
            revisions.append(revision)
            refreshTranscript()
            save()
            status = "updated"
          } catch { problem = error.localizedDescription }
        }
        log(Activity(stage: "asr.refine", result: status, at: clip.start, seconds: seconds))
        asrResult = status == "updated" ? "再認識しました" : "速報を維持しました"
        pump()
        return
      }
      switch output {
      case .failure(let e):
        asrFailures += 1
        asrResult = "\(asrFailures)区間で認識失敗 · 再試行できます"
        log(
          Activity(
            stage: "asr", result: "error", at: clip.start, seconds: seconds,
            track: clip.track.rawValue, duration: clip.duration, queue: clips.count))
        problem = "文字起こしに失敗しました。音声は保存済みです。" + e.localizedDescription
      case .success(let batch):
        do {
          for t in batch.rejected { try append(t, session.rejected) }
          rejected += batch.rejected
          for t in batch.turns { try append(t, session.transcript) }
          try append(clip.file, session.dir.appendingPathComponent("completed.jsonl"))
          let status =
            "\(batch.backend) · \(clip.track.name) \(stamp(clip.start + clip.duration))まで処理"
          asrResult =
            status + String(format: " · 直近 %.1f秒", seconds)
            + (asrFailures > 0 ? " · 失敗 \(asrFailures)件" : "")
          log(
            Activity(
              stage: "asr", result: "ok", at: clip.start, seconds: seconds,
              count: batch.turns.count,
              backend: batch.backend, filtered: batch.filtered, track: clip.track.rawValue,
              duration: clip.duration, queue: clips.count))
          refinements.add(clip, batch.turns)
          accept(batch.turns, clipStart: clip.start)
          if !batch.turns.isEmpty { save() }
        } catch { problem = error.localizedDescription }
      }
      pump()
    }
  }
  func cancelQueue() {
    guard state == .review else { return }
    clips.removeAll()
    refinements = RefinementQueue()
    asr?.cancel()
    engine.shutdown()
    asr = nil
    currentClip = nil
    asrResult = "文字起こしを中断"
    pending = 0
    problem = "未処理の音声は後から再処理できます。"
  }
  func retry() {
    guard state == .review, let session, pending == 0 else { return }
    do {
      let done: [String] = try readRows(session.dir.appendingPathComponent("completed.jsonl"))
      let index: [Clip] = try readRows(session.index)
      clips = index.filter { clip in
        !done.contains(clip.file) && clip.file.hasSuffix(".caf") && !clip.file.contains("/")
          && session.dir.appendingPathComponent(clip.file).resolvingSymlinksInPath().path
            == session.dir.appendingPathComponent(clip.file).path
      }
      activeOpt = opt
      asrFailures = 0
      problem = clips.isEmpty ? "未処理の音声はありません。" : ""
      pump()
    } catch { problem = error.localizedDescription }
  }
  func restore(_ folder: URL) {
    guard !locked else { return }
    clear()
    do {
      let archive = Session(dir: folder)
      let index: [Clip] = try readRows(archive.index)
      let old: [Utterance] = try readRows(archive.transcript)
      let messages: [Advice] = try readRows(archive.log)
      fixedContext = try archive.loadContext()
      session = archive
      meter.attach(archive.dir, restoring: true)
      rejected = try readRows(archive.rejected)
      revisions = (try? readRows(archive.revisions)) ?? []
      turns = old.sorted { $0.at < $1.at }
      results = messages
      let history: [Activity] =
        (try? readRows(archive.dir.appendingPathComponent("events.jsonl"))) ?? []
      decisions = history.filter { $0.stage.hasPrefix("assist.") && $0.result != "start" }
      let inputs = Set(index.map(\.track))
      recordedInputs = Track.allCases.filter { inputs.contains($0) }.map(\.name).joined(
        separator: " ＋ ")
      elapsed = index.map { $0.start + $0.duration }.max() ?? 0
      state = .review
      startClock()
    } catch { problem = error.localizedDescription }
  }
  func archives() -> [URL] {
    let list =
      (try? fs.contentsOfDirectory(
        at: sessions, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles))
      ?? []
    return list.filter {
      $0.resolvingSymlinksInPath().path == $0.path
        && fs.fileExists(atPath: $0.appendingPathComponent("tracks.jsonl").path)
    }.sorted { $0.lastPathComponent > $1.lastPathComponent }
  }
  func request(scribe: Bool, automatic: Bool = false, topic: MeetingTopic? = nil) {
    if topic != nil && (scribe || automatic || demo) { return }
    guard isAIReady else { return }
    if demo {
      demoReply(scribe: scribe)
      return
    }
    guard let session, scribe ? !writing : !checking else { return }
    let q =
      automatic || scribe
      ? "" : (topic.map { "「\($0.title)」の未解決事項に答え、次の確認手順を提案してください。" } ?? question).trimmingCharacters(in: .whitespacesAndNewlines)
    if !scribe && !automatic && q.isEmpty { return }
    let job = Child()
    let options = opt
    let usageMeter = meter
    let references = snapshot
    let meeting = context
    let material: [Utterance]
    let noteIDs = scribe ? turns.filter { !automatic || autoNotes.contains($0.id) }.map(\.id) : []
    let plan: AssistQueue.Plan?
    let focus: Utterance?
    // Manual notes may include earlier or restored turns. Keep them out of
    // the shared history used for subsequent automatic requests.
    let prior = topic?.markdown ?? (
      scribe && !automatic
      ? String(noteText.suffix(2400))
      : (scribe || liveChecks ? memory.text : ""))
    let tail = automatic && scribe ? preceding : ""
    let stage: String
    if scribe {
      focus = nil
      plan = nil
      stage = automatic ? "scribe.auto" : "scribe.manual"
      material = automatic ? TranscriptRevision.apply(revisions, to: turns.filter { autoNotes.contains($0.id) }) : revisedTurns
      guard !material.isEmpty else {
        noteResult = "発言待ち"
        return
      }
      lastNoteAt = Date()
      consecutiveQuestions = 0
      writing = true
      writer = job
    } else {
      if automatic {
        guard liveChecks, let next = queue.plan(in: turns.filter({ assistIDs.contains($0.id) }))
        else { return }
        plan = next
        consecutiveQuestions = next.focus == nil ? 0 : consecutiveQuestions + 1
        focus = next.focus
        material = next.material
        stage =
          next.issue != nil ? "assist.issue" : (focus == nil ? "assist.review" : "assist.question")
        checkResult = focus.map { "\(stamp($0.at)) の質問に回答中" } ?? "発言と資料を照合中"
        lastCheck = Date()
      } else {
        plan = nil
        if topic != nil {
          focus = nil
          material = []
          selectedTab = 0
          stage = "assist.topic"
        } else {
          focus = selection
          if let focus, turns.first(where: { $0.id == focus.id })?.text != focus.text {
            material = [focus]
          } else {
            material = focus.map { AssistQueue.nearby($0, in: turns) } ?? Array(revisedTurns.suffix(6))
          }
          stage = "assist.manual"
          question = ""
        }
      }
      automaticReader = automatic
      checking = true
      reader = job
    }
    let sourceTime = focus?.at ?? material.last?.at ?? elapsed
    let started = Date()
    let model = scribe ? options.scribe : options.assist
    log(
      Activity(stage: stage, result: "start", at: sourceTime, count: material.count, backend: model)
    )
    aiError = ""
    Task {
      let response = await Task.detached(priority: .userInitiated) {
        Result {
          return try Advisor.ask(
            material, snapshot: references, scribe: scribe, question: q, prior: prior,
            opt: options,
            child: job, context: meeting, focus: focus, automatic: automatic, preceding: tail,
            issueHint: plan?.issue, meter: usageMeter)
        }
      }.value
      objectWillChange.send()
      if scribe {
        guard writer === job else { return }
        writing = false
        writer = nil
      } else {
        guard reader === job else { return }
        checking = false
        reader = nil
        automaticReader = false
      }
      let seconds = Date().timeIntervalSince(started)
      var decision: AdvisorResult?
      @MainActor func finish(_ result: String) {
        log(
          Activity(
            stage: stage, result: result, at: sourceTime, seconds: seconds,
            count: material.count, backend: model, modelKind: decision?.modelKind,
            confidence: decision?.confidence,
            modelReason: decision?.modelReason,
            appReason: result == "duplicate" ? "duplicate" : decision?.appReason))
      }
      switch response {
      case .failure(let error):
        finish("error")
        responseState = "処理失敗"
        aiError =
          (scribe ? "書記" : "アシスト") + "　" + error.localizedDescription
          + "　Claude Code のログインとモデルを確認してください。"
        if topic == nil && !q.isEmpty && question.isEmpty { question = q }
        if automatic {
          let failures = (scribe ? failedNotes : failedChecks) + 1
          let retry = failures == 1 ? Date().addingTimeInterval(15) : Date.distantFuture
          let message = failures == 1 ? "処理失敗 · 15秒後に再試行" : "処理失敗 · 接続テスト成功後に再開"
          if scribe {
            failedNotes = failures
            noteRetry = retry
            noteResult = message
          } else {
            failedChecks = failures
            checkRetry = retry
            checkResult = message
          }
        } else if !scribe {
          checkResult = "質問の処理に失敗"
        }
      case .success(let outcome):
        decision = outcome
        let value = outcome.advice
        responseState = "応答あり"
        if let plan {
          queue.complete(plan, answered: value != nil)
          failedChecks = 0
          checkRetry = .distantPast
        }
        if automatic && scribe
          && (!liveChecks || noteIDs.allSatisfy(assistIDs.contains))
        {
          preceding = material.suffix(3).map(\.line).joined(separator: "\n")
        }
        if automatic && scribe && (value == nil || value?.text == lastAutoSummary) {
          // Consume this automatic batch only. The transcript stays available
          // to an explicit "ここまで要約" request.
          autoNotes.subtract(noteIDs)
          noteRetry = .distantPast
          failedNotes = 0
          noteResult = "確認済み · 新しい要点なし"
          finish("no_change")
          return
        }
        guard var a = value else {
          finish("none")
          if !scribe { checkResult = "確認済み · 該当なし · " + (decisions.last?.reasonLabel ?? "理由不明") }
          if !automatic { aiError = "根拠のある回答を取得できませんでした。" }
          return
        }
        if automatic && !scribe && !(focus.map { AssistQueue.explicit($0.text) } ?? false)
          && results.suffix(12).contains(where: {
            $0.kind == a.kind && !$0.quote.isEmpty && $0.quote == a.quote && $0.at == a.at
              && $0.question.isEmpty
          })
        {
          checkResult = "確認済み · 表示済みの内容"
          finish("duplicate")
          return
        }
        if scribe { a.coveredIDs = noteIDs }
        do {
          try append(a, session.log)
          results.append(a)
          if scribe {
            let covered = Set(noteIDs)
            if automatic {
              lastAutoSummary = a.text
              if !liveChecks || covered.isSubset(of: assistIDs) {
                memory.remember(a)
                if liveChecks { queue.update(a.topics ?? [], from: material, revisions: revisions) }
              }
            }
            autoNotes.subtract(covered)
            noteResult = "\(stamp(a.at)) 更新 · 新しい発言待ち"
            failedNotes = 0
            noteRetry = .distantPast
          } else {
            checkResult = "\(stamp(a.at)) · \(a.title)"
          }
          finish(a.kind)
          save()
        } catch {
          finish("save_error")
          if scribe {
            noteRetry = .distantFuture
            failedNotes = 2
            noteResult = "保存失敗 · 手動で再試行"
          }
          problem = error.localizedDescription
        }
      }
    }
  }
  func choose(_ turn: Utterance) {
    chosen = turn
    selected = turn.id
    if question.isEmpty {
      question =
        context.brief.isEmpty && context.folders.isEmpty
        ? "この発言をわかりやすく説明してください。"
        : "この発言の意味と、前提や資料との整合性を教えてください。"
    }
    selectedTab = 0
  }
  func showDemo() {
    guard !locked else { return }
    clear()
    state = .demo
    fixedContext = MeetingContext(
      title: "体験会の準備ミーティング",
      brief: "初めての参加者向けに、受付と当日の案内を確認する。\n参加者への事前連絡は運営チームが担当する。",
      folders: ["開催要項", "運営資料"])
    turns = [
      Utterance(at: 42, until: 49, track: .teams, text: "来月の体験会について、受付の流れを確認しましょう。"),
      Utterance(at: 54, until: 59, track: .mic, text: "参加できるのは何人まででしたっけ？"),
    ]
    elapsed = 59
    results = [
      Advice(
        at: 54, kind: "answer", text: "定員は30名です。開催要項では先着順としています。",
        quote: turns.last!.text, location: "01-開催要項/参加案内.md:8",
        source: "定員は先着30名とする。", model: opt.assist)
    ]
  }
  func advanceDemo() {
    if demoStep == 0 {
      turns.append(
        Utterance(at: 72, until: 77, track: .teams, text: "申し込みは開催前日の正午まで受け付けます。"))
      results.append(
        Advice(
          at: 72, kind: "correction", text: "運営資料では締め切りは開催の3日前です。受付期間を変更したか確認してください。",
          quote: turns.last!.text, location: "02-運営資料/受付手順.md:12",
          source: "申し込みは開催日の3日前の正午に締め切る。", model: opt.assist))
      demoStep = 1
      elapsed = 77
    } else if demoStep == 1 {
      turns.append(Utterance(at: 91, until: 98, track: .mic, text: "3日前で合っています。参加者への連絡は誰の担当でしたか？"))
      results.append(
        Advice(
          at: 91, kind: "answer", text: "事前メモでは運営チームの担当です。個人名はまだ挙がっていません。",
          quote: turns.last!.text, location: "事前メモ · 2 行目",
          source: "参加者への事前連絡は運営チームが担当する。", model: opt.assist))
      demoStep = 2
      elapsed = 98
    } else {
      showDemo()
    }
  }
  func demoReply(scribe: Bool) {
    if scribe {
      let note = [
        "00:42　体験会の受付方法を確認中。\n00:54　参加定員について質問が出た。",
        "00:54　定員について質問あり。\n01:12　申し込み締め切りを前日正午とする発言があった。日程は要確認。",
        "01:31　受付締め切りは開催の3日前と確認。\n次のアクション　参加者への連絡担当を確認する。",
      ][demoStep]
      let topic = MeetingTopic(
        title: "体験会の受付", point: demoStep == 2 ? "締め切りは開催の3日前です。" : "定員と申し込み条件を確認中です。", detail: note,
        issue: demoStep == 2 ? "連絡担当は誰か" : "参加定員は何人か")
      results.append(
        Advice(
          at: elapsed, kind: "summary", text: topic.markdown, model: opt.scribe, topics: [topic]))
    } else {
      var answer =
        results.last(where: {
          $0.kind != "summary"
            && ($0.at == turns.first(where: { $0.id == selected })?.at || selected == nil)
        }) ?? results[0]
      answer.id = UUID()
      answer.question = question
      answer.text = "デモ回答例　" + answer.text
      results.append(answer)
      question = ""
    }
  }
}
