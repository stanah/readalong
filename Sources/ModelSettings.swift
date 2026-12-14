import AppKit
import Foundation
import SwiftUI

@MainActor final class ModelManager: ObservableObject {
  @Published private(set) var installed = [String: URL]()
  @Published private(set) var other = [URL]()
  @Published private(set) var activeID: String?
  @Published private(set) var progress: Int64 = 0
  @Published private(set) var stopping = false
  @Published var note = ""
  @Published var error = ""
  let library = ModelLibrary()
  private var job: ModelDownload?

  private var paths: [String] {
    get { UserDefaults.standard.stringArray(forKey: "speechModelPaths") ?? [] }
    set { UserDefaults.standard.set(newValue, forKey: "speechModelPaths") }
  }

  func scan(_ opt: Options) {
    var found: [String: URL] = [:]
    var files = [URL]()
    let extra = paths
    for model in SpeechModel.catalog {
      if let file = library.locate(model, selected: opt.model, other: extra) {
        found[model.id] = file
      }
    }
    for name in [opt.model] + extra where !name.isEmpty && fs.isReadableFile(atPath: name) {
      let file = URL(fileURLWithPath: name)
      if !files.contains(file) && !found.values.contains(file) { files.append(file) }
    }
    installed = found
    other = files
  }

  func select(_ file: URL, studio: Studio) {
    do {
      try ModelLibrary.validate(file)
      let original = studio.opt.model
      var keep = paths
      for path in [original, file.path] where !path.isEmpty && fs.isReadableFile(atPath: path) {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if parent != library.folder.path && !keep.contains(path) { keep.append(path) }
      }
      paths = keep
      studio.opt.selectSpeechModel(file)
      studio.opt.save()
      studio.testResult = ""
      scan(studio.opt)
      error = ""
      note = (SpeechModel.entry(file.path)?.name ?? file.lastPathComponent) + " に切り替えました。"
    } catch {
      self.error = error.localizedDescription
      note = ""
    }
  }

  func download(_ model: SpeechModel, studio: Studio) {
    guard job == nil, !studio.locked else { return }
    let request = ModelDownload()
    job = request
    let target = library.target(model)
    activeID = model.id
    progress = 0
    note = ""
    error = ""
    studio.fetchingModel = true
    Task {
      defer {
        job = nil
        activeID = nil
        studio.fetchingModel = false
        stopping = false
        scan(studio.opt)
      }
      do {
        let report: @Sendable (Int64) -> Void = { [weak self] bytes in
          Task { @MainActor in
            if let self, self.job === request { self.progress = max(self.progress, bytes) }
          }
        }
        try await request.fetch(
          url: model.url, bytes: model.bytes, sha256: model.sha256,
          destination: target, progress: report)
        if stopping { throw CancellationError() }
        select(target, studio: studio)
      } catch is CancellationError {
        note = "ダウンロードを中止しました。使用中のモデルは変わりません。"
      } catch {
        self.error = error.localizedDescription
      }
    }
  }

  func cancel() {
    stopping = true
    job?.cancel()
  }

  func remove(_ item: SpeechModel, studio: Studio) {
    let file = library.target(item)
    guard !studio.locked, installed[item.id] == file, studio.opt.model != file.path else { return }
    do {
      try fs.trashItem(at: file, resultingItemURL: nil)
      scan(studio.opt)
      note = "\(item.name) をゴミ箱に移動しました。"
      error = ""
    } catch {
      self.error = "モデルをゴミ箱に移動できませんでした。"
    }
  }
}

struct ModelSettings: View {
  @ObservedObject var s: Studio
  @StateObject private var manager = ModelManager()
  @State private var deleting: SpeechModel?
  var blocked: Bool { s.locked }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("使用中のモデル").font(.caption).foregroundStyle(.secondary)
          Text(s.opt.speechTitle).font(.headline).lineLimit(1).help(s.opt.model)
        }
        Spacer()
        Button("手元の .bin を選ぶ…") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = true
          panel.canChooseDirectories = false
          panel.allowsMultipleSelection = false
          panel.prompt = "このモデルを使う"
          if panel.runModal() == .OK, let url = panel.url { manager.select(url, studio: s) }
        }.disabled(blocked).controlSize(.small)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if !manager.other.isEmpty {
            group("指定したファイル") {
              ForEach(manager.other, id: \.path) { file in
                if file != manager.other.first { Divider() }
                modelLine(nil, file: file)
              }
            }
          }
          ForEach([true, false], id: \.self) { japanese in
            let entries = SpeechModel.catalog.filter { $0.japanese == japanese }
            group(japanese ? "日本語向け" : "日本語を含む多言語") {
              ForEach(entries) { item in
                if item != entries.first { Divider() }
                modelLine(item, file: manager.installed[item.id])
              }
            }
          }
        }.padding(.vertical, 4).padding(.trailing, 6)
      }
      if let id = manager.activeID, let info = SpeechModel.catalog.first(where: { $0.id == id }) {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(info.name).font(.callout).bold()
            ProgressView(value: Double(manager.progress), total: Double(info.bytes))
            Text(
              manager.stopping
                ? "中止しています…"
                : manager.progress >= info.bytes
                  ? "ダウンロード完了 · SHA-256 を確認中…"
                  : "\(SpeechModel.pretty(manager.progress)) / \(info.size)　\(Int(100 * manager.progress / info.bytes))%"
            )
            .font(.caption).monospacedDigit()
          }
          Button("中止") { manager.cancel() }.disabled(manager.stopping)
        }
      } else if !manager.error.isEmpty {
        Label(manager.error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          .font(.callout).textSelection(.enabled)
      } else if !manager.note.isEmpty {
        Label(manager.note, systemImage: "checkmark.circle").foregroundStyle(.teal).font(.callout)
      } else if s.locked {
        Text("記録や処理が終わってからモデルを変更できます。").foregroundStyle(.secondary).font(.callout)
      }
      Text("ダウンロードを選んだときだけ Hugging Face に接続します。検証が終わるとモデルが切り替わります。音声はこの Mac 内で処理します。")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }.onAppear { manager.scan(s.opt) }
      .alert(
        "モデルをゴミ箱に移動しますか？",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { item in
        Button("キャンセル", role: .cancel) {}
        Button("ゴミ箱に移動", role: .destructive) { manager.remove(item, studio: s) }
      } message: { item in
        Text("\(item.name)（\(item.size)）を再び使うときは、ダウンロードし直せます。")
      }
  }

  private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.callout.bold()).foregroundStyle(.secondary)
      VStack(spacing: 0) { content() }
        .padding(.horizontal, 12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
    }
  }
  private func modelLine(_ model: SpeechModel?, file: URL?) -> some View {
    let selected = file != nil && s.opt.model == file?.path
    return HStack(spacing: 10) {
      Image(
        systemName: selected
          ? "checkmark.circle.fill" : (file == nil ? "arrow.down.circle" : "internaldrive")
      )
      .foregroundStyle(selected ? Color.teal : .secondary).font(.title3).frame(width: 20)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 7) {
          Text(model?.name ?? file?.lastPathComponent ?? "").font(.body.weight(.medium)).lineLimit(
            1)
          if let model { Text(model.size).font(.caption).foregroundStyle(.secondary) }
        }
        Text(model?.detail ?? file?.deletingLastPathComponent().path ?? "")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: 6)
      if selected {
        Text("使用中").font(.callout.bold()).foregroundStyle(.teal)
      } else if let file {
        if let model, file == manager.library.target(model) {
          Button {
            deleting = model
          } label: {
            Image(systemName: "trash")
          }.buttonStyle(.borderless)
            .help("ダウンロード済みモデルをゴミ箱に移動").disabled(blocked)
        }
        Button("使用する") { manager.select(file, studio: s) }.disabled(blocked)
      } else if let model {
        if manager.activeID == model.id {
          Text("取得中").foregroundStyle(.secondary)
        } else {
          Button("ダウンロードして使用") { manager.download(model, studio: s) }.disabled(blocked)
            .help("\(model.name)（\(model.size)）をダウンロードして使用")
        }
      }
    }.controlSize(.small).padding(.vertical, 10).frame(minHeight: 52).help(
      file?.path ?? model?.url.absoluteString ?? "")
  }
}
