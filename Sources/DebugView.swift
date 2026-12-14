import AVKit
import SwiftUI

struct DebugView: View {
  @ObservedObject var d: DebugController
  @ObservedObject var studio: Studio
  @State private var confirm = false
  @State private var edit: IssueEdit?
  @State private var archives = [URL]()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("デバッグ", systemImage: "ladybug").font(.title2.bold())
        Spacer()
        if !d.busy {
          Menu("過去の記録") {
            ForEach(archives, id: \.self) { dir in
              Button(dir.lastPathComponent) { d.restore(dir) }
            }
          }.fixedSize().disabled(archives.isEmpty)
          if let folder = d.folder {
            Button("保存先を開く") { NSWorkspace.shared.open(folder.dir) }
          }
        }
      }
      if !d.message.isEmpty { Text(d.message).foregroundStyle(.orange).textSelection(.enabled) }
      if d.busy { recording } else if let report = d.report { review(report) } else { setup }
    }.padding(20).frame(minWidth: 750, minHeight: 540)
      .onAppear { archives = d.archives() }
      .onDisappear { d.player?.pause() }
      .interactiveDismissDisabled(d.busy)
      .sheet(item: $edit) { draft in
        IssueEditor(d: d, studio: studio, draft: draft)
      }
      .alert("デバッグ記録を開始しますか？", isPresented: $confirm) {
        Button("キャンセル", role: .cancel) {}
        Button("記録を開始") {
          guard !studio.installingUpdate, !studio.debugBusy else { return }
          studio.debugBusy = true
          Task {
            await d.start(studio.opt)
            studio.debugBusy = false
            archives = d.archives()
          }
        }
      } message: {
        Text(
          (d.target?.label ?? "") + "\n指定ウィンドウの映像、マイク、対象へのクリック位置とスクロールを保存します。"
            + (d.ai ? "\n停止後、この記録の文字起こし全文を Claude Code に送ります。" : "\n外部への送信はありません。"))
      }
  }
  var setup: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("対象ウィンドウ").font(.headline)
      HStack {
        Picker("対象", selection: $d.targetID) {
          Text("ウィンドウを選択").tag(UInt32(0))
          ForEach(d.choices) { item in Text(item.label).tag(item.id) }
        }.labelsHidden()
        Button("一覧を取得") { Task { await d.list() } }
      }
      Text("Readalong 自身を調べる場合は、通常の Readalong ウィンドウを選択します。ウィンドウ名は一覧にのみ使用します。")
      Divider()
      Label("この Mac に保存", systemImage: "lock").font(.headline)
      Text("選択したウィンドウの映像とマイクを記録します。キー入力は取得しません。画面に表示された機密情報は映るため、入力前に一時停止してください。別ウィンドウは対象外です。")
      Toggle("停止後、文字起こし全文を Claude Code に送って整理する（今回のみ）", isOn: $d.ai)
      Text("オフの場合は端末内で問題候補を抽出します。どちらも動画、画像、音声、操作履歴を自動送信しません。")
        .foregroundStyle(.secondary)
      if !studio.opt.audioValid { Text("通常画面の設定で文字起こしモデルを準備してください。").foregroundStyle(.orange) }
      Spacer()
      HStack {
        Text("文字起こしと問題の整理は停止後に実行します。").foregroundStyle(.secondary)
        Spacer()
        Button("デバッグ記録を開始…") { confirm = true }.buttonStyle(.borderedProminent)
          .disabled(
            d.target == nil || !studio.opt.audioValid || studio.installingUpdate || studio.debugBusy
          )
      }
    }
  }
  var recording: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(d.target?.label ?? "").lineLimit(1)
      Spacer()
      HStack {
        Spacer()
        VStack(spacing: 16) {
          if d.phase == .recording || d.phase == .paused {
            Label(
              d.changing ? "切り替え中" : (d.phase == .paused ? "一時停止中" : "画面とマイクを記録中"),
              systemImage: d.phase == .paused ? "pause.circle" : "record.circle"
            )
            .foregroundStyle(d.phase == .paused ? Color.orange : Color.red)
            Text(stamp(d.elapsed)).monospacedDigit().font(.system(size: 42))
            HStack {
              Button(d.phase == .paused ? "再開" : "一時停止") {
                d.command(d.phase == .paused ? "resume" : "pause")
              }.disabled(d.changing)
              Button("停止して整理") { d.command("stop") }.buttonStyle(.borderedProminent)
            }
          } else {
            ProgressView()
            Text(
              d.phase == .starting ? "記録を準備中" : (d.phase == .stopping ? "記録を保存中" : "文字起こしと証拠を整理中"))
          }
        }
        Spacer()
      }
      Spacer()
      Text("一時停止を確認してから機密情報を扱ってください。経過時間には一時停止中も含みます。").foregroundStyle(.secondary)
    }
  }
  func detail(_ title: String, _ content: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.headline)
      Text(content.isEmpty ? "未確認" : content).textSelection(.enabled)
    }
  }
  func review(_ report: DebugReport) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("\(report.run.target.app)　\(stamp(report.run.duration))　問題候補 \(report.issues.count) 件")
          .font(.headline)
        Spacer()
        Button("引き継ぎ資料を表示") {
          if let folder = d.folder {
            NSWorkspace.shared.activateFileViewerSelecting([
              folder.dir.appendingPathComponent("HANDOFF.md")
            ])
          }
        }
        Button("新しい記録") {
          d.player?.pause()
          d.player = nil
          d.report = nil
          d.targetID = 0
          d.choices = []
          d.message = ""
        }
      }
      if !report.run.warnings.isEmpty {
        Text(report.run.warnings.joined(separator: "　")).foregroundStyle(.orange)
      }
      HSplitView {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(report.issues) { item in
              Button {
                d.selection = item.id
                if let e = item.evidence.first { d.seek(e.at) }
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  Text(
                    "\(item.code) · \(item.current.category.rawValue) · \(item.current.status.rawValue)"
                  ).font(.caption).foregroundStyle(.secondary)
                  Text(item.current.title).lineLimit(3)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                  .background(
                    d.selection == item.id ? Color.accentColor.opacity(0.12) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 9))
              }.buttonStyle(.plain)
            }
            Button("全発言・操作履歴") { d.selection = nil }
          }.padding(.trailing, 8)
        }.frame(minWidth: 205, idealWidth: 245, maxWidth: 315)
        VStack(alignment: .leading) {
          if let player = d.player {
            VideoPlayer(player: player).frame(minHeight: 150, idealHeight: 245, maxHeight: 320)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 10) {
              if let issue = d.issue {
                HStack {
                  Text(issue.current.title).font(.headline)
                  Spacer()
                  Button("編集…") {
                    d.player?.pause()
                    edit = IssueEdit(session: report.run.id, revision: issue.current, quote: nil)
                  }
                }
                ForEach(issue.evidence) { e in
                  HStack {
                    Button("\(stamp(e.at)) の発言") { d.seek(e.at) }
                    if let path = e.image, let folder = d.folder {
                      Button("静止画") {
                        let url = folder.dir.appendingPathComponent(path).resolvingSymlinksInPath()
                        if url.path.hasPrefix(
                          folder.dir.resolvingSymlinksInPath().path + "/evidence/"),
                          ["jpg", "png"].contains(url.pathExtension)
                        {
                          NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                      }
                    }
                    Button("直前から再生") {
                      d.seek(e.start)
                      d.player?.play()
                    }.disabled(d.player == nil)
                  }
                  Text(e.quotation).textSelection(.enabled)
                  ForEach(e.events) { event in
                    Button(event.line) { d.seek(event.at) }.buttonStyle(.link)
                  }
                }
                Divider()
                let item = issue.current
                detail("実際の動作（発言による報告）", item.actual)
                detail("期待する動作", item.expected)
                detail("再現手順候補", item.steps.joined(separator: "\n"))
                detail("受け入れ条件案", item.acceptance)
                detail("未確認事項", item.unknown)
                Text("変更履歴").font(.headline)
                ForEach(issue.history.indices, id: \.self) { n in
                  let h = issue.history[n]
                  Text("\(h.origin)　\(h.status.rawValue)　\(h.title)　\(h.actual)　\(h.expected)")
                    .textSelection(
                      .enabled)
                }
              } else {
                Text("全発言・操作履歴").font(.headline)
                if report.turns.isEmpty { Text("認識された発言はありません。") }
                ForEach(report.timeline) { entry in
                  switch entry {
                  case .speech(let n, let t):
                    HStack(alignment: .top) {
                      Button(t.line) { d.seek(t.at) }.buttonStyle(.link)
                      Spacer()
                      Menu("問題に追加") {
                        Button("新しい問題…") {
                          d.seek(t.at)
                          edit = IssueEdit(
                            session: report.run.id, revision: report.draft(for: n), quote: t.line)
                        }
                        ForEach(report.issues) { prior in
                          Button("\(prior.code)　\(prior.current.title)") {
                            d.seek(t.at)
                            edit = IssueEdit(
                              session: report.run.id,
                              revision: report.draft(for: n, addingTo: prior), quote: t.line)
                          }.disabled(prior.evidence.contains { $0.id == t.id })
                        }
                      }.fixedSize()
                    }
                  case .operation(let event):
                    Button(event.line) { d.seek(event.at) }.buttonStyle(.plain)
                      .font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }
        }.padding(.leading, 10).frame(minWidth: 420)
      }
    }
  }
}

private struct IssueEdit: Identifiable {
  let id = UUID()
  let session: UUID
  let revision: DebugRevision
  let quote: String?
}

private struct IssueEditor: View {
  @ObservedObject var d: DebugController
  @ObservedObject var studio: Studio
  let draft: IssueEdit
  @State private var revision: DebugRevision
  @State private var steps: String
  @State private var saving = false
  @State private var errorText = ""
  @Environment(\.dismiss) private var dismiss

  init(d: DebugController, studio: Studio, draft: IssueEdit) {
    self.d = d
    self.studio = studio
    self.draft = draft
    _revision = State(initialValue: draft.revision)
    _steps = State(initialValue: draft.revision.steps.joined(separator: "\n"))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(draft.quote == nil ? "問題を編集" : "発言を問題に追加").font(.title2.bold())
      if let quote = draft.quote { Text(quote).lineLimit(3).textSelection(.enabled) }
      ScrollView {
        Form {
          TextField("タイトル", text: $revision.title, axis: .vertical)
          Picker("分類", selection: $revision.category) {
            ForEach(DebugKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          Picker("状態", selection: $revision.status) {
            ForEach(DebugState.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          TextField("実際の動作", text: $revision.actual, axis: .vertical)
          TextField("期待する動作", text: $revision.expected, axis: .vertical)
          LabeledContent("再現手順（1行に1つ）") {
            TextEditor(text: $steps).frame(minHeight: 88)
          }
          TextField("受け入れ条件", text: $revision.acceptance, axis: .vertical)
          TextField("未確認事項", text: $revision.unknown, axis: .vertical)
        }.textFieldStyle(.roundedBorder).padding(6)
      }.disabled(saving)
      if !errorText.isEmpty { Text(errorText).foregroundStyle(.orange) }
      HStack {
        Text("元の発言と変更履歴を残し、引き継ぎ資料を更新します。").font(.caption)
        Spacer()
        Button("キャンセル") { dismiss() }.disabled(saving)
        Button("保存") {
          guard !saving && !studio.installingUpdate && !studio.debugBusy else { return }
          saving = true
          studio.debugBusy = true
          revision.steps = steps.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespaces)
          }.filter { !$0.isEmpty }
          Task {
            defer {
              saving = false
              studio.debugBusy = false
            }
            do {
              try await d.saveRevision(revision, sessionID: draft.session)
              dismiss()
            } catch { errorText = error.localizedDescription }
          }
        }.buttonStyle(.borderedProminent)
          .disabled(
            saving || revision.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(20).frame(width: 650, height: 550).interactiveDismissDisabled(saving)
  }
}
