import AppKit
import Darwin
import SwiftUI

@MainActor final class UpdateController: ObservableObject {
  @Published var available: Release?
  @Published var message = ""
  @Published var checking = false
  @Published var show = false
  @Published var warnDraft = false
  private var source: UpdateSource = .github
  private var requestID = UUID()
  private var restartPending = false

  // A SwiftUI sheet can intercept NSApp.terminate before the app delegate sees it.
  // Complete the handoff only after the sheet has gone away, while still idle.
  func panelDidClose(_ s: Studio) {
    guard restartPending else { return }
    restartPending = false
    DispatchQueue.main.async {
      s.disconnect()
      s.installingUpdate = false
      NSApp.terminate(nil)
      // AppKit can decline termination during a modal transition. The replacement
      // is running and the old, never-recording instance has no ongoing work.
      if s.state == .ready && !s.locked && !s.debugBusy { Darwin.exit(EXIT_SUCCESS) }
    }
  }

  func check(online: Bool) {
    guard !checking else { return }
    let id = UUID()
    requestID = id
    if online { checking = true }
    Task {
      let result = await Task.detached(priority: .utility) {
        Result { () throws -> (Release, UpdateSource)? in
          let folder = Upgrade.local
          if fs.fileExists(atPath: folder.appendingPathComponent("latest.json").path) {
            let local = UpdateSource.local(folder)
            do {
              let item = try Release.read(local.manifest())
              if item.build > Upgrade.build { return (item, local) }
            } catch { if !online { throw error } }
          }
          guard online else { return nil }
          let item = try Release.read(UpdateSource.github.manifest())
          return (item, .github)
        }
      }.value
      guard requestID == id else { return }
      checking = false
      switch result {
      case .success(let response):
        guard let (release, origin) = response else {
          if source != .github { available = nil }
          return
        }
        if release.build > Upgrade.build {
          available = release
          source = origin
          message = ""
        } else {
          available = nil
          message = "Readalong \(Upgrade.version) は最新です。"
        }
      case .failure(let error):
        message = error.localizedDescription
      }
    }
  }
  var origin: String { source == .github ? "GitHub · stanah/readalong" : "この Mac" }

  func install(_ s: Studio) {
    guard let item = available, !s.locked && !s.debugBusy, !checking, s.state == .ready else { return }
    requestID = UUID()
    s.installingUpdate = true
    message = "更新ファイルを取得して署名を確認しています…"
    let upgrade = Upgrade(
      target: Bundle.main.bundleURL, priorBuild: Upgrade.build, release: item, source: source)
    Task {
      do {
        let swap = try await Task.detached(priority: .userInitiated) { try upgrade.prepare() }.value
        guard s.state == .ready, !s.testing, !s.preparing, !s.pinging else {
          swap.discard()
          throw Problem("処理が終了してから更新してください。")
        }
        message = "Readalong を再起動しています…"
        do { try swap.apply() } catch {
          swap.discard()
          throw error
        }
        s.opt.save()
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = true
        do {
          let next = try await NSWorkspace.shared.openApplication(
            at: swap.target, configuration: config)
          guard next.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            next.bundleIdentifier == Upgrade.identifier,
            next.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
              == swap.target.resolvingSymlinksInPath().standardizedFileURL.path
          else {
            throw Problem("新しいアプリを開けませんでした。")
          }
        } catch {
          do { try swap.rollBack() } catch {
            throw Problem("再起動できません。旧版を \(swap.directory.path) に保管しました。")
          }
          swap.discard()
          throw Problem("新版を起動できなかったため、元の版に戻しました。")
        }
        swap.discard()
        restartPending = true
        show = false
      } catch {
        s.installingUpdate = false
        message = error.localizedDescription
      }
    }
  }
}

struct UpdatePanel: View {
  @ObservedObject var s: Studio
  @ObservedObject var updater: UpdateController

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 14) {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
        VStack(alignment: .leading, spacing: 5) {
          Text("Readalong").font(.title2.bold())
          Text("現在のバージョン　\(Upgrade.version)").foregroundStyle(.secondary)
        }
        Spacer()
        if s.installingUpdate || updater.checking { ProgressView().controlSize(.small) }
      }
      Divider()
      if let release = updater.available {
        Text("\(release.version) に更新できます").font(.headline)
        Text("\(updater.origin) から取得し、署名を確認して再起動します。録音・ノート・設定はそのまま残ります。")
      }
      if updater.checking {
        Text("GitHub で最新版を確認しています…")
      } else if !updater.message.isEmpty {
        Text(updater.message).textSelection(.enabled)
      }
      Text("GitHub への接続には、この Mac の GitHub CLI のログインを使います。更新時に音声や会議の内容は送りません。")
        .font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("閉じる") { updater.show = false }.keyboardShortcut(.cancelAction)
          .disabled(s.installingUpdate)
        Spacer()
        if updater.available != nil {
          Button("更新して再起動") {
            if s.draft.isEmpty { updater.install(s) } else { updater.warnDraft = true }
          }.keyboardShortcut(.defaultAction).disabled(s.locked || s.debugBusy || updater.checking)
        } else {
          Button("もう一度確認") { updater.check(online: true) }
            .disabled(s.locked || s.debugBusy || updater.checking)
        }
      }
    }.padding(22).frame(width: 440).fixedSize(horizontal: false, vertical: true)
      .interactiveDismissDisabled(s.installingUpdate)
      .alert("入力中の会議情報を破棄して更新しますか？", isPresented: $updater.warnDraft) {
        Button("キャンセル", role: .cancel) {}
        Button("破棄して更新", role: .destructive) { updater.install(s) }
      } message: {
        Text("未保存の会議名、メモ、参照先は再起動すると消えます。")
      }
  }
}
