import AppKit
import SwiftUI

extension Advice {
  var copyText: String {
    let by = model.isEmpty ? "" : " · \(model.capitalized)"
    return [
      "[\(stamp(at))] \(title)" + by,
      question.isEmpty ? "" : "質問　" + question,
      quote.isEmpty ? "" : "発言　「" + quote + "」",
      text, location, source,
    ].filter { !$0.isEmpty }.joined(separator: "\n")
  }
}

struct CopyText: View {
  let title: String
  let label: String?
  let value: () -> String
  @State private var success: Bool?

  init(_ title: String, label: String? = nil, value: @escaping () -> String) {
    self.title = title
    self.label = label
    self.value = value
  }

  private var feedback: String {
    guard let success else { return title }
    return success ? "コピーしました" : "コピーできませんでした"
  }

  var body: some View {
    Button {
      let text = value()
      guard !text.isEmpty else { return }
      let board = NSPasteboard.general
      board.clearContents()
      success = board.setString(text, forType: .string)
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { success = nil }
    } label: {
      HStack(spacing: 4) {
        Image(
          systemName: success.map { $0 ? "checkmark" : "exclamationmark.triangle" } ?? "doc.on.doc"
        )
        .frame(width: 16, height: 18)
        if let label { Text(label).font(.caption) }
      }.contentShape(Rectangle())
    }.buttonStyle(.borderless).help(feedback).accessibilityLabel(feedback)
  }
}

struct SummaryInterval: View {
  @Binding var seconds: Int
  var body: some View {
    Picker("自動要約", selection: $seconds) {
      Text("手動のみ").tag(0)
      ForEach([15, 30, 60, 90, 180, 300], id: \.self) { seconds in
        Text("\(seconds) 秒ごと").tag(seconds)
      }
    }
  }
}

struct ConnectionTest: View {
  @ObservedObject var s: Studio
  var body: some View {
    Button("接続テスト") { s.testConnection() }
      .controlSize(.small)
      .disabled(!s.enabled || s.demo || s.pinging || s.preparing || s.inTransition)
      .help("Claude Code に確認用の短文だけを送り、応答を確認します。")
  }
}

struct NotebookView: View {
  @ObservedObject var s: Studio
  @State private var follow = true
  private var notes: [Advice] { s.results.filter { $0.kind == "summary" } }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Label("書記", systemImage: "note.text").font(.headline).foregroundStyle(.teal)
        ModelMenu(title: "書記のモデル", name: $s.opt.scribe)
        if !s.demo {
          SummaryInterval(seconds: $s.opt.interval).labelsHidden().fixedSize().controlSize(.small)
            .help("自動要約の間隔")
        }
        Spacer(minLength: 0)
        Button("ここまで要約") { s.request(scribe: true) }.controlSize(.small)
          .disabled(!s.isAIReady || s.turns.isEmpty || s.writing)
      }
      HStack {
        if s.writing { ProgressView().controlSize(.mini) }
        Text(s.scribeStatus).foregroundStyle(.secondary).fixedSize(
          horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if !notes.isEmpty {
          Toggle("追従", isOn: $follow).toggleStyle(.switch).controlSize(.mini)
            .accessibilityLabel("書記ノートの最新の要約に追従").fixedSize()
          CopyText("書記ノートをすべてコピー", label: "全件コピー") { s.noteText }
            .fixedSize()
        }
      }.font(.caption)
      if notes.isEmpty {
        Text(s.isAIReady ? "決定事項や未解決の問いを時系列で残します。" : "Claude Code をオンにすると要約できます。")
          .font(.callout).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
              ForEach(notes) { note in
                VStack(alignment: .leading, spacing: 4) {
                  Divider()
                  HStack {
                    Text(stamp(note.at)).monospacedDigit()
                    Text(note.model.capitalized)
                    if note.id == s.latestNote?.id { Text("最新").foregroundStyle(.teal) }
                    Spacer()
                    CopyText("この要約をコピー") { note.copyText }
                  }.font(.caption).foregroundStyle(.secondary)
                  Text(note.text).textSelection(.enabled).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                }.id(note.id)
              }
            }.padding(.trailing, 4)
          }
          .onChange(of: s.latestNote?.id, initial: true) { _, id in
            if follow, let id { proxy.scrollTo(id, anchor: .bottom) }
          }
          .onChange(of: follow) { _, enabled in
            if enabled, let id = s.latestNote?.id { proxy.scrollTo(id, anchor: .bottom) }
          }
        }
      }
    }.padding(.horizontal, 15).padding(.vertical, 12)
  }
}
