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
  @State private var expanded = Set<String>()

  var body: some View {
    let outline = s.outline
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
        if s.latestNote != nil {
          CopyText("書記ノートをすべてコピー", label: "全件コピー") { s.noteText }.fixedSize()
        }
      }.font(.caption)
      if s.latestNote == nil {
        Text(s.isAIReady ? "話題ごとに要点、決定、未解決事項をまとめます。" : "Claude Code をオンにすると要約できます。")
          .font(.callout).foregroundStyle(.secondary)
        Spacer(minLength: 0)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(outline.topics) { topic in
              Divider()
              Button {
                if !expanded.insert(topic.id).inserted { expanded.remove(topic.id) }
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  HStack {
                    Image(systemName: expanded.contains(topic.id) ? "chevron.down" : "chevron.right")
                      .foregroundStyle(.teal)
                    Text(topic.title).fontWeight(.semibold)
                    Spacer()
                    if topic.issue?.isEmpty == false { Text("未解決").font(.caption).foregroundStyle(.orange) }
                    if topic.decision?.isEmpty == false { Text("決定あり").font(.caption).foregroundStyle(.teal) }
                  }
                  Text(topic.point).fixedSize(horizontal: false, vertical: true)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
              if expanded.contains(topic.id) {
                Text(topic.details.isEmpty ? topic.point : topic.details)
                  .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                CopyText("この話題をコピー", label: "話題をコピー") { topic.markdown }
              }
            }
            if !outline.legacy.isEmpty {
              Divider()
              Text("以前の記録").font(.headline)
              Text(outline.legacy.joined(separator: "\n\n")).textSelection(.enabled)
            }
          }.padding(.trailing, 4)
        }
      }
    }.padding(.horizontal, 15).padding(.vertical, 12)
  }
}
