import AppKit
import SwiftUI

struct MeetingEditor: View {
  @ObservedObject var s: Studio
  @State private var saved = [MeetingContext]()
  @State private var replace = false
  @State private var removeName: String?
  @State private var preview = false
  @State private var clearField = false
  private var locked: Bool { s.enabled || s.preparing }
  private var currentSaved: Bool { saved.contains(s.draft) }
  private var previous: String { UserDefaults.standard.string(forKey: "repo") ?? "" }
  private func chooseFolders() {
    let panel = NSOpenPanel()
    panel.title = "参照フォルダの追加"
    panel.message = "資料やコードのあるフォルダを選んでください。⌘ キーで複数選択できます。"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = true
    panel.prompt = "追加"
    if panel.runModal() == .OK { s.draft.add(panel.urls) }
  }
  private func save() {
    do { saved = try ContextPresets().store(s.draft) } catch {
      s.problem = error.localizedDescription
    }
  }
  private var templates: some View {
    HStack(spacing: 8) {
      Label("会議のコンテキスト", systemImage: "text.alignleft").font(.headline)
      Spacer()
      Menu {
        ForEach(saved, id: \.name) { item in
          Button(item.name) { s.draft = item }
        }
        if !previous.isEmpty {
          Button("旧版の参照先を追加") { s.draft.add([URL(fileURLWithPath: previous)]) }
        }
        if !saved.isEmpty {
          Divider()
          Menu("保存済みの設定を削除") {
            ForEach(saved, id: \.name) { item in
              Button(item.name) { removeName = item.name }
            }
          }
        }
        if !s.draft.isEmpty {
          Divider()
          Button("入力をクリア") { clearField = true }
        }
        if saved.isEmpty && s.draft.isEmpty && previous.isEmpty {
          Text("保存した設定はありません")
        }
      } label: {
        Text("呼び出す")
      }.fixedSize().disabled(locked)
      Button(currentSaved ? "保存済み" : "保存") {
        if saved.contains(where: { $0.name == s.draft.name }) { replace = true } else { save() }
      }.disabled(s.draft.name.isEmpty || currentSaved || s.draft.issue != nil)
        .help("会議名を付けるとメモとフォルダの組み合わせをこの Mac に保存できます。")
    }
    .controlSize(.small)
    .alert("同じ会議名の設定を更新しますか？", isPresented: $replace) {
      Button("キャンセル", role: .cancel) {}
      Button("更新する") { save() }
    }
    .alert("入力をクリアしますか？", isPresented: $clearField) {
      Button("キャンセル", role: .cancel) {}
      Button("クリア", role: .destructive) { s.draft = MeetingContext() }
    } message: {
      Text("保存済みの設定は残ります。")
    }
    .alert(
      "「\(removeName ?? "")」の設定を削除しますか？",
      isPresented: Binding(
        get: { removeName != nil }, set: { if !$0 { removeName = nil } }
      ), presenting: removeName
    ) { name in
      Button("キャンセル", role: .cancel) {}
      Button("削除", role: .destructive) {
        do { saved = try ContextPresets().remove(name) } catch {
          s.problem = error.localizedDescription
        }
      }
    } message: { _ in
      Text("過去の記録や元のフォルダはそのまま残ります。")
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      templates
      TextField("会議名（任意）", text: $s.draft.title)
        .textFieldStyle(.roundedBorder).controlSize(.large).disabled(locked)
      VStack(alignment: .leading, spacing: 7) {
        HStack {
          Text("事前メモ").fontWeight(.medium)
          Spacer()
          Text("書記・アシスト").font(.caption).foregroundStyle(.secondary)
        }
        ZStack(alignment: .topLeading) {
          TextEditor(text: $s.draft.brief)
            .font(.body).lineSpacing(3).scrollContentBackground(.hidden).padding(7)
            .accessibilityLabel("事前メモ").disabled(locked)
          if s.draft.brief.isEmpty {
            Text("会議の目的、前回の決定、用語など\n例）来月の体験会に向けて、参加条件と日程を確認する。")
              .font(.body).lineSpacing(4).foregroundStyle(.tertiary)
              .padding(.horizontal, 12).padding(.top, 8).allowsHitTesting(false)
          }
        }.frame(minHeight: 84, idealHeight: 116, maxHeight: 145)
          .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
        if let issue = s.draft.issue { Text(issue).font(.caption).foregroundStyle(.orange) }
      }
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("参照フォルダ").fontWeight(.medium)
          if !s.draft.folders.isEmpty {
            Text("\(s.draft.folders.count)").monospacedDigit().foregroundStyle(.secondary)
          }
          Spacer()
          Text("アシストのみ").font(.caption).foregroundStyle(.secondary)
        }
        if !s.draft.folders.isEmpty {
          ScrollView {
            VStack(spacing: 7) {
              ForEach(s.draft.folders, id: \.self) { path in
                HStack(spacing: 9) {
                  Image(systemName: "folder.fill").foregroundStyle(.blue)
                  Text(path).lineLimit(1).truncationMode(.middle).help(path).font(.callout)
                  Spacer()
                  Button {
                    s.draft.folders.removeAll { $0 == path }
                  } label: {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                  }.buttonStyle(.plain).help("参照から外す").accessibilityLabel("外す　" + path).disabled(
                    locked)
                }
              }
            }.padding(.vertical, 3)
          }.frame(height: min(86, 28 * CGFloat(s.draft.folders.count)))
        }
        HStack {
          Button(action: chooseFolders) { Label("フォルダを追加…", systemImage: "folder.badge.plus") }
            .disabled(locked)
          if !s.draft.folders.isEmpty {
            Button("対象ファイルを確認") { preview = true }.disabled(s.preparing)
          } else {
            Text("複数選択可").foregroundStyle(.secondary).font(.caption)
          }
        }
        Text(
          locked
            ? "変更するには Claude Code をオフにしてください。"
            : "Markdown、テキスト、CSV、ソースコードなど。Git 管理下では追跡済みのファイルを対象にします。"
        )
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .onAppear {
      do { saved = try ContextPresets().all() } catch { s.problem = "保存した設定を読み込めませんでした。" }
    }
    .sheet(isPresented: $preview) { ReferencePreview(paths: s.draft.folders, active: s.snapshot) }
  }
}

struct ReferencePreview: View {
  let paths: [String]
  let active: Snapshot?
  @Environment(\.dismiss) private var dismiss
  @State private var guide = ""
  @State private var files = [String]()
  @State private var error = ""
  @State private var search = ""
  @State private var job = Child()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("対象ファイルを確認").font(.title2.bold())
      Text(
        active == nil ? "この Mac 上で確認します。Claude Code をオンにするときに再取得します。" : "アシストが参照できる、接続時点のファイルです。"
      )
      .foregroundStyle(.secondary)
      if !error.isEmpty {
        Text(error).foregroundStyle(.orange)
        Spacer()
      } else if files.isEmpty {
        ProgressView("参照先を確認中…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          Text(guide).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }.frame(maxHeight: 70)
        TextField("ファイル名で絞り込む", text: $search).textFieldStyle(.roundedBorder)
        List(
          search.isEmpty ? files : files.filter { $0.localizedCaseInsensitiveContains(search) },
          id: \.self
        ) { path in
          Text(path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
      }
      HStack {
        if !files.isEmpty { Text("全 \(files.count) 件").foregroundStyle(.secondary) }
        Spacer()
        Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(22).frame(width: 590, height: 460)
      .task {
        if let active {
          guide = active.guide
          files = active.files.sorted()
          return
        }
        let child = job
        let selected = paths
        do {
          let result = try await Task.detached(priority: .utility) {
            let copy = try Snapshot.prepare(selected, child: child)
            defer { try? fs.removeItem(at: copy.root) }
            return (copy.guide, copy.files.sorted())
          }.value
          guide = result.0
          files = result.1
        } catch { self.error = error.localizedDescription }
      }
      .onDisappear { job.cancel() }
  }
}

struct ContextDetail: View {
  let context: MeetingContext
  let demo: Bool
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("会議のコンテキスト").font(.title2.bold())
      if demo { Text("デモ用の架空の会議です。実際のフォルダは参照しません。").foregroundStyle(.secondary) }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(context.name.isEmpty ? "会議名なし" : context.name).font(.headline)
          Divider()
          Label("事前メモ", systemImage: "note.text").fontWeight(.semibold)
          Text(context.brief.isEmpty ? "なし" : context.brief).lineSpacing(3)
          Divider()
          Label("参照フォルダ", systemImage: "folder").fontWeight(.semibold)
          if context.folders.isEmpty { Text("なし") }
          ForEach(context.folders.indices, id: \.self) { i in
            Text(String(format: "%02d  ", i + 1) + context.folders[i])
          }
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Spacer()
        Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(22).frame(width: 540, height: 410)
  }
}
