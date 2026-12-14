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
  @State private var selectedTitle: String?

  var body: some View {
    let outline = s.outline
    let selected = outline.topics.first { $0.title == selectedTitle } ?? outline.topics.first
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
      HSplitView {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            if outline.topics.isEmpty { Text("話題一覧").foregroundStyle(.secondary) }
            ForEach(outline.topics) { topic in
              VStack(alignment: .leading, spacing: 5) {
                Button { selectedTitle = topic.title } label: {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(topic.title).fontWeight(.semibold).lineLimit(2)
                    Text(topic.point).font(.callout).lineLimit(2).foregroundStyle(.secondary)
                  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                HStack {
                  Text(topic.issue?.isEmpty == false ? "未解決" : topic.action?.isEmpty == false ? "対応" : topic.decision?.isEmpty == false ? "決定" : "要点")
                    .font(.caption).foregroundStyle(.teal)
                  Spacer()
                  Button("アシストへ") {
                    selectedTitle = topic.title
                    s.request(scribe: false, topic: topic)
                  }.controlSize(.small).disabled(!s.isAIReady || s.checking || s.demo)
                }
              }.padding(6).background(Color.teal.opacity(selected?.id == topic.id ? 0.13 : 0))
            }
          }.padding(.trailing, 6)
        }.frame(minWidth: 145, idealWidth: 210)
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            if let selected {
              Text(selected.title).font(.headline)
              Text(selected.point).textSelection(.enabled)
              Text(selected.details).textSelection(.enabled)
              CopyText("この話題をコピー", label: "話題をコピー") { selected.markdown }
            } else if outline.legacy.isEmpty {
              Text(s.isAIReady ? "要約すると最初の話題の詳細がここに表示されます。" : "Claude Code をオンにすると要約できます。").foregroundStyle(.secondary)
            }
            if !outline.legacy.isEmpty {
              Text("以前の記録").font(.headline)
              Text(outline.legacy.joined(separator: "\n\n")).textSelection(.enabled)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
        }.frame(minWidth: 160)
      }
    }.padding(.horizontal, 15).padding(.vertical, 12)
  }
}
