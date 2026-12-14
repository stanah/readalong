import AppKit
import Foundation
import SwiftUI

@MainActor final class GuardWindow: NSObject, NSApplicationDelegate, NSWindowDelegate {
  weak var studio: Studio?
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if studio?.locked == true || studio?.debugBusy == true {
      studio?.problem = "終了するには記録を止め、処理が終わるまでお待ちください。"
      return .terminateCancel
    }
    studio?.disconnect()
    return .terminateNow
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
@main struct ReadalongApp: App {
  @Environment(\.openWindow) private var openWindow
  @StateObject var debug = DebugController()
  @StateObject var studio = Studio()
  @StateObject var updater = UpdateController()
  @NSApplicationDelegateAdaptor(GuardWindow.self) var delegate
  var body: some Scene {
    Window("Readalong", id: "main") {
      MainView(s: studio, updater: updater)
        .onAppear {
          delegate.studio = studio
          updater.check(online: false)
          NSApp.activate(ignoringOtherApps: true)
        }
        .onChange(of: studio.locked, initial: true) { _, locked in
          DispatchQueue.main.async {
            for win in NSApp.windows
            where win.isVisible && win.canBecomeMain && win.title != "Readalong デバッグ" {
              win.standardWindowButton(.closeButton)?.isEnabled = !locked
            }
          }
        }
    }.defaultSize(width: 1050, height: 725).windowResizability(.contentSize)
      .commands {
        CommandGroup(replacing: .newItem) {
          Button("デバッグモード…") { openWindow(id: "debug") }.disabled(studio.installingUpdate)
        }
        CommandGroup(after: .appInfo) {
          Button("アップデートを確認…") { updater.show = true }
            .disabled(studio.state != .ready || studio.debugBusy || studio.locked || updater.show)
        }
      }
    Window("Readalong デバッグ", id: "debug") {
      DebugView(d: debug, studio: studio)
        .onChange(of: studio.debugBusy, initial: true) { _, busy in
          DispatchQueue.main.async {
            for win in NSApp.windows where win.title == "Readalong デバッグ" {
              win.standardWindowButton(.closeButton)?.isEnabled = !busy
            }
          }
        }
    }.defaultSize(width: 880, height: 700)
      .restorationBehavior(.disabled)
  }
}
private let models = ["haiku", "sonnet", "opus"]
private let teal = Color(red: 0.08, green: 0.56, blue: 0.49)
struct ModelMenu: View {
  let title: String
  @Binding var name: String
  var body: some View {
    Picker(title, selection: $name) {
      ForEach(models, id: \.self) { Text($0.capitalized).tag($0) }
    }.labelsHidden().fixedSize().controlSize(.small).help(title)
  }
}
struct TokenBudgetView: View {
  @ObservedObject var s: Studio
  @State private var showing = false
  @State private var draft = ""

  var body: some View {
    let usage = s.usage
    let limit = s.opt.tokenLimit
    let warning = limit > 0 && Double(usage.total) >= Double(limit) * 0.8
    let value = usage.total.formatted() + (usage.unknown ? "＋不明" : "")
    let ceiling = limit > 0 ? " / " + limit.formatted() : ""
    Button {
      draft = String(limit)
      showing = true
    } label: {
      Text(value + ceiling + " トークン").monospacedDigit().lineLimit(1)
        .foregroundStyle(s.budgetStop != nil ? Color.red : warning ? Color.orange : Color.primary)
    }.help("Claude Code の使用量と上限を確認・変更します")
    .popover(isPresented: $showing) {
      VStack(alignment: .leading, spacing: 12) {
        Text("この記録のトークン使用量").font(.headline)
        LabeledContent("入力", value: usage.input.formatted())
        LabeledContent("出力", value: usage.output.formatted())
        LabeledContent("キャッシュ作成", value: usage.cacheWrite.formatted())
        LabeledContent("キャッシュ読込", value: usage.cacheRead.formatted())
        Divider()
        LabeledContent("合計", value: value).bold()
        if limit > 0 && !usage.unknown {
          ProgressView(value: min(1, Double(usage.total) / Double(limit)))
          Text("残り " + max(0, limit - usage.total).formatted() + " トークン")
        }
        if let stop = s.budgetStop { Text(stop).foregroundStyle(.red) }
        if usage.unknown { Text("使用量が不明な処理があります。上限設定中は追加送信を停止します。").foregroundStyle(.orange) }
        Text("書記・アシスト・Web検索・接続テストの合計です。契約全体の使用量とは異なります。")
        Divider()
        Text("記録ごとの上限（0で無制限）").bold()
        HStack {
          TextField("例 50000", text: $draft).textFieldStyle(.roundedBorder)
          Button("保存") {
            if let number = Int(draft) { s.setTokenLimit(number); showing = false }
          }.disabled(s.aiBusy || (Int(draft) ?? -1) < 0)
        }
        if s.aiBusy { Text("処理が終了すると変更できます。") }
        Text("次回も同じ上限を使います。応答後に上限に達すると次の送信を止めます。処理中の分で超過する場合があります。録音と文字起こしは続きます。")
          .foregroundStyle(.secondary)
      }.font(.callout).foregroundStyle(.primary).frame(width: 330).fixedSize(horizontal: false, vertical: true).padding(18)
    }
  }
}

struct AssistWebToggle: View {
  @ObservedObject var s: Studio

  var body: some View {
    Toggle("アシストのWeb検索を許可", isOn: Binding(
      get: { s.opt.webSearch },
      set: { s.opt.setWebSearch($0) }
    ))
    .toggleStyle(.switch).controlSize(.small)
    .disabled(s.checking || s.inTransition || s.installingUpdate)
    .help("Claude Code が必要に応じて検索語を外部に送信します。選択は次回も引き継ぎます。")
  }
}

struct Setup: View {
  @ObservedObject var s: Studio
  @Environment(\.dismiss) private var dismiss
  func choose(save: (String) -> Void) {
    let p = NSOpenPanel()
    p.canChooseDirectories = false
    p.canChooseFiles = true
    p.allowsMultipleSelection = false
    p.prompt = "選択"
    if p.runModal() == .OK, let url = p.url { save(url.path) }
  }
  @State private var category = 0
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("設定").font(.title2.bold())
        Spacer()
        Picker("設定項目", selection: $category) {
          Text("文字起こしモデル").tag(0)
          Text("認識と言語").tag(1)
          Text("Claude Code").tag(2)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 425).disabled(s.fetchingModel)
      }
      if category == 0 {
        ModelSettings(s: s)
      } else if category == 1 {
        Form {
          Section("音声認識") {
            LabeledContent("モデル", value: s.opt.speechTitle)
            Picker("言語", selection: $s.opt.language) {
              Text("日本語").tag("ja")
              Text("英語").tag("en")
              Text("自動").tag("auto")
            }.disabled(s.opt.japaneseOnly)
            if s.opt.japaneseOnly {
              Text("Kotoba-Whisper は日本語で認識します。").font(.caption).foregroundStyle(.secondary)
            }
            Picker("処理方法", selection: $s.opt.cpu) {
              Text("自動（GPU 優先）").tag(false)
              Text("CPU のみ").tag(true)
            }
            TextField(
              "認識のヒント（任意）", text: $s.opt.vocabulary, prompt: Text("例　SwiftUI, 仕様書, Readalong"))
            Text("用語をカンマで区切ります。先頭200文字を Mac 内の文字起こしに使い、次回も引き継ぎます。")
              .font(.caption).foregroundStyle(.secondary)
          }
          Section("保存先") {
            Text(s.opt.model).font(.callout).textSelection(.enabled)
            Text(s.opt.audioValid ? "ローカルの whisper-cli とモデルを検出" : "whisper-cli とモデルの両方が必要です。")
              .foregroundStyle(s.opt.audioValid ? teal : Color.orange).font(.callout)
          }
        }.formStyle(.grouped).disabled(s.locked)
      } else {
        Form {
          Section("Claude Code") {
            HStack {
              TextField("実行ファイル", text: $s.opt.claude)
              Button("参照…") { choose { s.opt.claude = $0 } }
            }.disabled(s.enabled || s.preparing)
            if s.enabled { Text("実行ファイルを変更するには Claude Code をオフにします。").font(.callout) }
            HStack {
              Text("書記")
              ModelMenu(title: "書記のモデル", name: $s.opt.scribe)
              Spacer()
              Text("アシスト")
              ModelMenu(title: "アシストのモデル", name: $s.opt.assist)
            }.disabled(s.checking || s.writing || s.pinging)
            AssistWebToggle(s: s)
            Text("オンにすると、自動・手動の質問で必要なときにClaudeが検索します。会話や資料に基づく検索語が外部に送られ、ログに残る場合があります。").font(.caption).foregroundStyle(.secondary)
            SummaryInterval(seconds: $s.opt.interval)
            Text("こちらは文字起こし後の文章を扱うモデルです。Claude Code の接続先で動作し、Mac へのダウンロードは不要です。")
              .font(.caption).foregroundStyle(.secondary)
          }
        }.formStyle(.grouped)
      }
      Divider()
      HStack {
        if s.state == .ready && category != 2 {
          Button("音声認識をテスト") { s.testSpeech() }.disabled(
            s.locked || !s.opt.audioValid || !s.opt.hasInput)
          if s.testing { ProgressView().controlSize(.small) }
          if !s.testResult.isEmpty {
            Text(s.testResult).font(.caption).lineLimit(3).foregroundStyle(.secondary)
          } else {
            Text(s.opt.cpu ? "CPU のみ" : "自動（GPU 優先）").font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button("完了") {
          s.opt.save()
          dismiss()
        }.keyboardShortcut(.defaultAction).disabled(s.fetchingModel)
      }
    }.padding(20).frame(width: 676, height: 590)
      .interactiveDismissDisabled(s.fetchingModel)
      .onChange(of: s.opt.language) { _, _ in s.testResult = "" }
      .onChange(of: s.opt.cpu) { _, _ in s.testResult = "" }
  }
}
struct AdviceItem: View {
  let a: Advice
  var dense = false
  var color: Color {
    a.kind == "correction"
      ? .orange : a.kind == "hypothesis" ? .orange : a.kind == "check" ? .secondary : .purple
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Image(
          systemName: a.kind == "correction"
            ? "exclamationmark.triangle.fill"
            : a.kind == "check" ? "questionmark.circle" : "sparkles"
        ).foregroundStyle(color)
        Text(a.title).font(.headline)
        Spacer()
        Text(stamp(a.at)).monospacedDigit().foregroundStyle(.secondary)
        CopyText("回答と根拠をコピー") { a.copyText }
      }
      if !a.question.isEmpty { Text(a.question).fontWeight(.semibold) }
      if !a.quote.isEmpty { Text("「" + a.quote + "」").font(.callout).foregroundStyle(.secondary) }
      Text(a.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      if !a.location.isEmpty {
        VStack(alignment: .leading, spacing: 7) {
          Text(a.location).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
          if a.kind == "web" {
            ForEach(a.source.components(separatedBy: "\n"), id: \.self) { raw in
              if let url = AssistSearch.source(raw) {
                Link(raw, destination: url).font(.caption).lineLimit(2)
              }
            }
          } else {
            Text(a.source).font(.system(size: 12, design: .monospaced)).fixedSize(
              horizontal: false, vertical: true)
          }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(
          Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
      }
      if !dense {
        Text(
          a.model.capitalized + " · "
            + (a.kind == "correction" ? "AI の指摘です。前後の条件も確認してください。" : "回答候補")
        ).font(.caption).foregroundStyle(.secondary)
      }
    }.textSelection(.enabled).padding(13).frame(maxWidth: .infinity, alignment: .leading)
      .background(color.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
  }
}
struct MainView: View {
  @ObservedObject var s: Studio
  @ObservedObject var updater: UpdateController
  @State private var setup = false
  @State private var consent = false
  @State private var startConfirm = false
  @State private var details = false
  @Environment(\.openWindow) private var openWindow
  @State private var showDecisions = false
  @State private var latest = true
  @State private var raw = false
  @State private var fullSize: NSRect?
  @State private var history = [URL]()
  @State private var showHistory = false
  private var canStart: Bool {
    s.state == .ready && !s.locked && s.opt.audioValid && s.opt.hasInput && s.draft.issue == nil
  }
  var messages: [Advice] {
    s.results.filter {
      $0.kind != "summary"
        && (s.selectedTab == 0 || $0.kind == "correction" || $0.kind == "check"
          || $0.kind == "hypothesis")
    }
  }
  private var consentMessage: String {
    let title = s.context.name.isEmpty ? "会議名なし" : s.context.name
    var lines = [
      "対象　\(title)（\(s.context.summary)）\n",
      "書記とアシストには会議名と事前メモを送ります。",
      "書記はオンにした後の音声区間を自動で要約します。前回末尾の最大3件も参照します。手動要約は有効化前を含む全発言とノートの抜粋を送ります。",
      "アシストは具体的な質問、書記が拾った未解決事項や資料と照合する発言を最大6件ずつ送ります。手動では質問文と、選んだ発言の前後または直近の発言を最大6件送ります。",
      "両方の役割が、今回の接続中に作った自動要約の抜粋（最大2,400文字）を会話の背景として使います。",
    ]
    if !s.context.folders.isEmpty {
      lines.append("アシストは選んだフォルダ名と関連ファイルの内容も参照します。共有できる資料だけを選んでください。")
    }
    if s.opt.webSearch {
      lines.append("アシストのWeb検索はオンです。Claudeが必要と判断すると、会話や資料をもとにした検索語を外部に送信します。")
    }
    lines.append("接続テストには確認用の短文だけを送ります。音声は送信しません。")
    return lines.joined(separator: "\n")
  }
  var body: some View {
    VStack(spacing: 0) {
      top
      Divider()
      if !s.problem.isEmpty { infoBar(s.problem) { s.problem = "" } }
      if !s.aiError.isEmpty { infoBar(s.aiError) { s.aiError = "" } }
      if let warning = s.signalWarning {
        Label(warning, systemImage: "waveform.slash").font(.callout).foregroundStyle(.orange)
          .padding(6)
      }
      if s.state == .ready {
        welcome
      } else if s.mini {
        compact
      } else {
        HSplitView {
          transcript.frame(minWidth: 335, idealWidth: 430, maxWidth: .infinity)
          VSplitView {
            NotebookView(s: s).frame(minHeight: 180, idealHeight: 290)
            assistant.frame(minHeight: 225, maxHeight: .infinity)
          }.frame(minWidth: 405, idealWidth: 560, maxWidth: .infinity)
        }
      }
      Divider()
      bottom
    }
    .frame(
      minWidth: s.mini ? 400 : 800, maxWidth: s.mini ? 500 : .infinity,
      minHeight: s.mini ? 450 : 610, maxHeight: s.mini ? 720 : .infinity
    )
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      if s.state == .ready && !s.locked && !updater.show { updater.check(online: false) }
    }
    .sheet(isPresented: $updater.show, onDismiss: { updater.panelDidClose(s) }) {
      UpdatePanel(s: s, updater: updater)
        .onAppear { if updater.available == nil { updater.check(online: true) } }
    }
    .sheet(isPresented: $details) { ContextDetail(context: s.context, demo: s.demo) }
    .sheet(isPresented: $setup) { Setup(s: s) }
    .sheet(isPresented: $showHistory) { archive }
    .alert("Claude Code にテキストを送りますか？", isPresented: $consent) {
      Button("キャンセル", role: .cancel) {}
      Button("この記録で有効にする") { s.toggleAI(true) }
    } message: {
      Text(consentMessage)
    }
    .alert("記録を開始しますか？", isPresented: $startConfirm) {
      Button("キャンセル", role: .cancel) {}
      Button("記録を開始") { Task { await s.start() } }
    } message: {
      Text(
        s.opt.inputNotice + "\n音声と会議の設定をこの Mac に保存します。他の人の音声を収録する場合は了承を確認してください。"
          + (s.enabled ? "\nClaude Code へのテキスト送信が有効です。アシストのWeb検索は\(s.opt.webSearch ? "オン" : "オフ")です。" : "\nClaude Code はオフです。"))
    }
  }
  func infoBar(_ message: String, dismiss: @escaping () -> Void) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
      Text(message).font(.callout).lineLimit(4).textSelection(.enabled)
      Spacer()
      Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel(
        "通知を閉じる")
    }.padding(10).background(Color.orange.opacity(0.09))
  }
  func resize() {
    guard
      let win = NSApp.keyWindow ?? NSApp.mainWindow
        ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
    else { return }
    if !s.mini { fullSize = win.frame }
    s.mini.toggle()
    let mini = s.mini
    DispatchQueue.main.async {
      win.level = mini ? .floating : .normal
      let box = win.frame
      let small = NSRect(x: box.maxX - 432, y: box.maxY - 560, width: 432, height: 560)
      win.setFrame(mini ? small : (fullSize ?? box), display: true, animate: false)
    }
  }
  var top: some View {
    HStack(spacing: 11) {
      if !s.mini {
        Image(systemName: "waveform").font(.system(size: 18, weight: .semibold)).foregroundStyle(
          .white
        ).frame(width: 34, height: 34).background(
          .blue.gradient, in: RoundedRectangle(cornerRadius: 9))
        VStack(alignment: .leading, spacing: 3) {
          Text(s.state == .ready || s.context.name.isEmpty ? "Readalong" : s.context.name)
            .font(.headline).lineLimit(1)
          Text(
            s.demo
              ? "デモ  ·  録音・外部送信なし"
              : s.state == .review
                ? [s.recordedInputs, s.context.summary].filter { !$0.isEmpty }.joined(
                  separator: "  ·  ")
                : s.opt.inputName + "  ·  " + s.context.summary
          )
          .foregroundStyle(.secondary).font(.caption).lineLimit(1)
        }
        Spacer()
        if s.state == .ready {
          Text("v" + Upgrade.version).font(.caption).foregroundStyle(.secondary)
          Button {
            updater.show = true
          } label: {
            Label(
              updater.available.map { "\($0.version) に更新…" } ?? "アップデートを確認…",
              systemImage: "arrow.down.circle")
          }.disabled(s.locked).help("この Mac と GitHub で配布された更新を確認します。")
        }
        if s.state != .ready {
          Button("コンテキスト") { details = true }
        }
      }
      if s.state != .ready {
        Circle().fill(s.state == .recording ? Color.red : s.demo ? Color.blue : Color.secondary)
          .frame(width: 8, height: 8)
        Text(s.timerLabel).font(.callout)
        Text(stamp(s.elapsed)).font(.system(.callout, design: .monospaced))
        if s.mini { Spacer() }
      }
      if s.isActive {
        Button {
          s.pause()
        } label: {
          Image(systemName: s.state == .paused ? "play.fill" : "pause.fill")
        }.help(s.state == .paused ? "記録を再開" : "一時停止")
        Button("終了") { Task { await s.stop() } }.foregroundStyle(.red)
      } else if s.state == .review || s.demo {
        Button(s.demo ? "デモを閉じる" : "新しい記録") {
          if s.mini { resize() }
          s.clear()
        }.disabled(s.locked)
      }
      if s.state != .ready {
        Button(action: resize) {
          Image(systemName: s.mini ? "arrow.up.left.and.arrow.down.right" : "pip.enter")
        }.help(s.mini ? "標準表示" : "ミニ表示")
      }
      if !s.mini {
        Button {
          setup = true
        } label: {
          Image(systemName: "slider.horizontal.3")
        }.help("設定").disabled(s.inTransition)
      }
    }.padding(.horizontal, s.mini ? 11 : 18).padding(.vertical, s.mini ? 9 : 13)
  }
  var welcome: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 17) {
          HStack {
            Text("新しい記録").font(.system(size: 25, weight: .bold))
            Spacer()
            Button("デバッグモード…") { openWindow(id: "debug") }.disabled(s.installingUpdate)
            Button("デモを試す") { s.showDemo() }.disabled(s.locked)
            Button("過去の記録") {
              history = s.archives()
              showHistory = true
            }.disabled(s.locked)
          }
          HStack(alignment: .top, spacing: 16) {
            MeetingEditor(s: s)
              .frame(maxWidth: .infinity, alignment: .leading).padding(19)
              .background(.background, in: RoundedRectangle(cornerRadius: 13))
              .overlay(RoundedRectangle(cornerRadius: 13).stroke(.quaternary))
            VStack(alignment: .leading, spacing: 13) {
              inputs.disabled(s.testing)
              Divider()
              HStack {
                Label("文字起こし", systemImage: "captions.bubble").font(.headline)
                Spacer()
                Button("モデルを選ぶ…") { setup = true }.controlSize(.small)
              }
              Text(
                s.opt.audioValid
                  ? s.opt.speechTitle
                  : (fs.isExecutableFile(atPath: s.opt.whisper)
                    ? "モデルを選ぶとダウンロードできます。" : "whisper-cli が必要です。")
              )
              .font(.callout).foregroundStyle(s.opt.audioValid ? teal : Color.orange).lineLimit(1)
              HStack {
                Label(s.opt.cpu ? "CPU のみ" : "自動（GPU 優先）", systemImage: "cpu")
                  .font(.callout).foregroundStyle(s.opt.cpu ? Color.orange : Color.secondary)
                Spacer()
                if s.opt.cpu {
                  Button("自動に切り替え") {
                    s.opt.cpu = false
                    s.opt.save()
                    s.testResult = ""
                  }.controlSize(.small).disabled(s.testing)
                }
              }
              HStack {
                Button("音声認識をテスト") { s.testSpeech() }.disabled(
                  s.locked || !s.opt.audioValid || !s.opt.hasInput)
                if s.testing { ProgressView().controlSize(.small) }
              }
              Text(
                s.testing
                  ? "サンプルを認識中…" : (s.testResult.isEmpty ? "テストはマイクや Teams を使いません。" : s.testResult)
              )
              .font(.caption).foregroundStyle(.secondary).fixedSize(
                horizontal: false, vertical: true)
              Divider()
              HStack {
                Label("Claude Code", systemImage: "sparkles").font(.headline)
                Spacer()
                if s.preparing || s.pinging { ProgressView().controlSize(.mini) }
                Text(s.connectionStatus).font(.caption).foregroundStyle(.secondary)
                aiSwitch.labelsHidden()
              }
              HStack(spacing: 6) {
                Text("書記")
                ModelMenu(title: "書記のモデル", name: $s.opt.scribe)
                Spacer(minLength: 4)
                Text("アシスト")
                ModelMenu(title: "アシストのモデル", name: $s.opt.assist)
              }
              HStack {
                SummaryInterval(seconds: $s.opt.interval).fixedSize().controlSize(.small)
                Spacer()
                if s.enabled { ConnectionTest(s: s) }
              }
              if s.enabled {
                Text("接続テストでは確認用の短文だけを送信します。")
                  .font(.caption).foregroundStyle(.secondary)
              }
            }.frame(width: 282, alignment: .leading).padding(19)
              .background(.background, in: RoundedRectangle(cornerRadius: 13))
              .overlay(RoundedRectangle(cornerRadius: 13).stroke(.quaternary))
          }.fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: 945).padding(23).frame(maxWidth: .infinity)
      }
      Divider()
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          AssistWebToggle(s: s)
          Text("Claude Code がオンのとき、必要に応じて検索語を外部に送信します。選択は次回も引き継ぎます。")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Spacer()
        Button {
          startConfirm = true
        } label: {
          Label("記録を開始", systemImage: "record.circle").padding(.horizontal, 9)
        }.controlSize(.large).buttonStyle(.borderedProminent).disabled(!canStart)
      }.frame(maxWidth: 945).padding(.horizontal, 23).padding(.vertical, 10)
    }.background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
  }
  var inputs: some View {
    VStack(alignment: .leading, spacing: 11) {
      Label("記録する音声", systemImage: "waveform").font(.headline)
      HStack {
        Image(systemName: "person.2.fill").foregroundStyle(.secondary).frame(width: 19)
        Text("Teams の音声")
        Spacer()
        Toggle("Teams の音声", isOn: $s.opt.teams).labelsHidden()
      }
      HStack {
        Image(systemName: "mic.fill").foregroundStyle(.secondary).frame(width: 19)
        Text("自分のマイク")
        Spacer()
        Toggle("自分のマイク", isOn: $s.opt.microphone).labelsHidden()
      }
      Text(s.opt.inputNotice).font(.callout).fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(
          !s.opt.hasInput || s.opt.teams && s.opt.microphone ? Color.orange : Color.secondary)
    }.toggleStyle(.switch).controlSize(.small)
  }
  func meter(_ t: Track) -> some View {
    let level = s.levels[t]
    let db = 20 * log10(max(0.000001, Double(level ?? 0)))
    let status =
      level == nil
      ? (s.state == .paused ? "停止" : "待機") : (db < -75 ? "無音" : "\(Int(db.rounded())) dB")
    return HStack(spacing: 4) {
      Image(systemName: t == .mic ? "mic" : "person.2")
      Text(t.name)
      ProgressView(value: min(1, max(0, (db + 75) / 75)))
        .tint(db > -2 ? Color.orange : teal).frame(width: 46)
      Text(status).monospacedDigit().frame(width: 42, alignment: .trailing)
    }.font(.caption).foregroundStyle(.secondary).help("各入力のピーク値（dBFS）")
  }
  var transcript: some View {
    let visible = raw ? (s.turns + s.rejected).sorted { $0.at < $1.at } : s.paragraphs
    return VStack(spacing: 0) {
      HStack {
        Label("文字起こし", systemImage: "waveform").font(.headline)
        Spacer()
        Toggle("原文", isOn: $raw).toggleStyle(.switch).controlSize(.mini)
          .help("ノイズ候補を含む認識結果を区切りごとに表示")
        Toggle("追従", isOn: $latest).toggleStyle(.switch).controlSize(.mini)
          .accessibilityLabel("最新の発言に追従")
        CopyText("文字起こしをすべてコピー", label: "全件コピー") {
          visible.map(\.line).joined(separator: "\n")
        }.disabled(visible.isEmpty)
      }.padding(.horizontal, 15).padding(.top, 14)
      HStack {
        if s.pending > 0 { ProgressView().controlSize(.mini) }
        Text(s.asrStatus).foregroundStyle(.secondary).font(.caption)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }.padding(.horizontal, 15).padding(.vertical, 8)
      if s.isActive {
        HStack {
          if s.opt.teams { meter(.teams) }
          if s.opt.microphone { meter(.mic) }
          Spacer()
        }.padding(.horizontal, 15).padding(.bottom, 9)
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            if visible.isEmpty {
              Text(s.isActive ? "音声を検出した区間から、発言をここに表示します。" : "発言の記録はまだありません。").font(.callout)
                .foregroundStyle(.secondary).padding()
            }
            ForEach(visible) { t in
              VStack(alignment: .leading, spacing: 6) {
                HStack {
                  Button {
                    s.choose(t)
                  } label: {
                    HStack {
                      Label(
                        t.track.name, systemImage: t.track == .mic ? "mic.fill" : "person.2.fill"
                      )
                      .foregroundStyle(t.track == .mic ? Color.blue : Color.purple).fontWeight(
                        .medium)
                      Text(stamp(t.at)).monospacedDigit().foregroundStyle(.secondary)
                      Spacer()
                      if raw && s.rejected.contains(where: { $0.id == t.id }) {
                        Text("ノイズ候補").foregroundStyle(.secondary)
                      }
                      if s.selected == t.id {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.blue)
                      } else {
                        Label("質問", systemImage: "bubble.left").foregroundStyle(.secondary)
                      }
                    }.contentShape(Rectangle())
                  }.buttonStyle(.plain).help("この発言について質問する")
                    .accessibilityLabel("\(stamp(t.at)) の \(t.track.name) の発言について質問")
                  CopyText("この発言をコピー") { t.line }
                }.font(.caption)
                Text(t.text).textSelection(.enabled).multilineTextAlignment(.leading)
                  .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
                  .onTapGesture { s.choose(t) }
              }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(
                  s.selected == t.id ? Color.accentColor.opacity(0.10) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 10)
                ).id(t.id)
            }
          }.padding(.horizontal, 8).padding(.bottom, 12)
        }.onChange(of: visible.last?.until, initial: true) { _, _ in
          if latest, let id = visible.last?.id { proxy.scrollTo(id, anchor: .bottom) }
        }
        .onChange(of: latest) { _, enabled in
          if enabled, let id = visible.last?.id { proxy.scrollTo(id, anchor: .bottom) }
        }
      }
      Divider()
      HStack {
        if s.demo {
          Button(s.demoStep < 2 ? "次の発言" : "最初に戻る") { s.advanceDemo() }.buttonStyle(
            .borderedProminent)
        } else if let session = s.session {
          Button("保存先") { NSWorkspace.shared.open(session.dir) }
          if s.state == .review {
            if s.pending > 0 {
              Button("処理を停止") { s.cancelQueue() }
            } else {
              Button("未処理分を再試行") { s.retry() }
            }
          }
        }
        Spacer()
        Text("\(visible.count) 件").font(.caption).foregroundStyle(.secondary)
      }.padding(12)
    }.background(Color(nsColor: .controlBackgroundColor))
  }
  var assistant: some View {
    VStack(spacing: 8) {
      HStack {
        Label("アシスト", systemImage: "sparkles").font(.headline).foregroundStyle(.purple)
        ModelMenu(title: "アシストのモデル", name: $s.opt.assist)
        Spacer()
        if s.checking { ProgressView().controlSize(.small) }
        if !s.demo {
          Toggle("自動", isOn: Binding(get: { s.liveChecks }, set: { s.setLiveChecks($0) }))
            .toggleStyle(.switch).controlSize(.small)
            .help("具体的な質問と、事前メモや資料との食い違いを確認します。独り言や重複する質問は抑えます。")
        }
      }
      HStack {
        Text(s.assistStatus).foregroundStyle(.secondary).font(.caption)
          .frame(maxWidth: .infinity, alignment: .leading).fixedSize(
            horizontal: false, vertical: true)
        Button("判定履歴") { showDecisions = true }.controlSize(.small).disabled(s.decisions.isEmpty)
      }
      .sheet(isPresented: $showDecisions) {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("アシストの判定履歴").font(.headline)
            Spacer()
            Button("閉じる") { showDecisions = false }
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
              ForEach(s.decisions.indices.reversed(), id: \.self) { i in
                let event = s.decisions[i]
                Text("\(stamp(event.at ?? 0))　\(event.stage)　\(event.result)").font(.callout.bold())
                Text(
                  "AI　\(event.modelKind ?? "記録なし")　\(event.confidence ?? "")　\(event.modelReason == nil ? "" : event.modelReasonLabel)"
                )
                Text("アプリ　\(event.reasonLabel)").foregroundStyle(.secondary)
                Divider()
              }
            }.textSelection(.enabled)
          }
        }.padding(20).frame(width: 540, height: 440)
      }
      HStack {
        Picker("表示", selection: $s.selectedTab) {
          Text("すべて").tag(0)
          Text(
            "注意・要確認 \(s.results.filter{$0.kind=="check" || $0.kind=="correction" || $0.kind=="hypothesis"}.count)"
          ).tag(1)
        }.pickerStyle(.segmented).labelsHidden()
        CopyText("表示中のアシストを根拠と一緒にコピー", label: "一覧コピー") {
          messages.map(\.copyText).joined(separator: "\n\n")
        }.fixedSize().disabled(messages.isEmpty)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          if messages.isEmpty {
            Text(
              s.selectedTab == 1
                ? "まだ指摘はありません。" : "具体的な質問への回答や、根拠を確認できた食い違いを表示します。発言を選んで直接質問することもできます。"
            ).font(
              .callout
            ).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(
              .top, 8)
          }
          ForEach(messages.reversed()) { item in AdviceItem(a: item) }
        }
      }
      composer
    }.padding(.horizontal, 15).padding(.vertical, 12)
  }
  var composer: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let t = s.selection {
        HStack {
          Text(stamp(t.at) + "　" + t.text).lineLimit(1).font(.caption)
          Spacer()
          if !s.demo { Text("前後含め最大6件").font(.caption).fixedSize() }
          Button {
            s.selected = nil
          } label: {
            Image(systemName: "xmark.circle.fill")
          }.buttonStyle(.plain).accessibilityLabel("発言の選択を解除")
        }.foregroundStyle(.secondary)
      }
      HStack {
        TextField(s.demo ? "デモの回答例を表示" : "発言や資料について質問…", text: $s.question, axis: .vertical)
          .lineLimit(1...3).textFieldStyle(.roundedBorder)
        Button {
          s.selectedTab = 0
          s.request(scribe: false)
        } label: {
          Image(systemName: "arrow.up")
        }.buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
          .help("質問する（⌘Return）").accessibilityLabel("質問を送信")
          .disabled(
            !s.isAIReady || s.checking
              || s.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }
  var compact: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label(s.asrStatus, systemImage: "waveform")
        Spacer(minLength: 0)
        CopyText("文字起こしをすべてコピー", label: "全文") {
          s.paragraphs.map(\.line).joined(separator: "\n")
        }.disabled(s.turns.isEmpty)
      }.font(.caption).foregroundStyle(.secondary)
      if let t = s.paragraphs.last {
        Text(t.line).lineLimit(3).font(.callout).textSelection(.enabled)
      }
      HStack {
        if s.demo { Button(s.demoStep < 2 ? "次の発言" : "最初に戻る") { s.advanceDemo() } }
        Button("要約") { s.request(scribe: true) }.disabled(
          !s.isAIReady || s.writing || s.turns.isEmpty)
        CopyText("書記ノートをすべてコピー", label: "ノート") { s.noteText }
          .disabled(s.latestNote == nil)
        Spacer()
        if s.checking || s.writing { ProgressView().controlSize(.small) }
        Text("アシスト · " + s.opt.assist.capitalized).font(.caption).foregroundStyle(.secondary)
      }
      VStack(alignment: .leading, spacing: 3) {
        Label(s.scribeStatus, systemImage: "note.text").foregroundStyle(teal)
        Label(s.assistStatus, systemImage: "sparkles").foregroundStyle(.purple)
      }.font(.caption)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          if let a = s.results.last(where: { $0.kind != "summary" }) {
            AdviceItem(a: a, dense: true)
          }
          if s.latestNote != nil { Text(s.noteText).font(.callout).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      composer
    }.padding(14)
  }
  var aiSwitch: some View {
    Toggle(
      "Claude Code",
      isOn: Binding(
        get: { s.enabled },
        set: { if $0 { consent = true } else { s.toggleAI(false) } }
      )
    ).toggleStyle(.switch).controlSize(.small).disabled(s.inTransition)
  }
  var bottom: some View {
    HStack(spacing: 10) {
      if !s.mini {
        Label(s.demo ? "サンプル" : "音声は Mac 内のみ", systemImage: "lock.shield").foregroundStyle(teal)
      }
      if !s.demo { TokenBudgetView(s: s).layoutPriority(1) }
      Spacer()
      if !s.demo {
        if s.preparing || s.pinging { ProgressView().controlSize(.mini) }
        if !s.mini {
          if let snap = s.snapshot {
            Text("テキスト送信を許可  ·  参照 \(s.context.folders.count) フォルダ · \(snap.files.count) 件").help(
              snap.guide)
          } else if s.enabled {
            Text(s.preparing ? "参照先を準備中…" : "テキスト送信を許可")
          } else {
            Text("テキスト送信なし")
          }
        }
        if s.state != .ready {
          if s.enabled && !s.mini { ConnectionTest(s: s) }
          Text(s.connectionStatus).fixedSize()
          aiSwitch
        }
      } else {
        Text("事前メモ · 参照フォルダ 2 件")
      }
    }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 10).padding(.horizontal, 15)
  }
  var archive: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("過去の記録").font(.title2.bold())
      List(history, id: \.self) { u in
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            if let title = try? Session(dir: u).loadContext().name, !title.isEmpty {
              Text(title).fontWeight(.medium).lineLimit(1)
            }
            Text(u.lastPathComponent).monospacedDigit().font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Button("開く") {
            s.restore(u)
            showHistory = false
          }
          Button("Finder") { NSWorkspace.shared.open(u) }
        }
      }.overlay { if history.isEmpty { Text("保存された音声はまだありません。").foregroundStyle(.secondary) } }
      HStack {
        Spacer()
        Button("閉じる") { showHistory = false }.keyboardShortcut(.cancelAction)
      }
    }.padding(20).frame(width: 490, height: 390)
  }
}
