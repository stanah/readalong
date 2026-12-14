import SwiftUI

struct ClaudeSettings: View {
  @ObservedObject var s: Studio

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        Text("書記")
        ModelMenu(title: "書記のモデル", name: $s.opt.scribe)
        Spacer(minLength: 4)
        Text("アシスト")
        ModelMenu(title: "アシストのモデル", name: $s.opt.assist)
      }.disabled(s.checking || s.writing || s.pinging)
      VStack(alignment: .leading, spacing: 4) {
        AssistWebToggle(s: s)
        Text("Claude が必要に応じて会話や資料に基づく検索語を外部に送信します。ログに残る場合があります。選択は次回も引き継ぎます。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      SummaryInterval(seconds: $s.opt.interval).fixedSize().controlSize(.small)
      HStack {
        Text("トークン使用量").font(.callout)
        Spacer()
        TokenBudgetView(s: s, showLimit: true)
      }
    }
  }
}

struct TokenBudgetView: View {
  @ObservedObject var s: Studio
  var showLimit = false
  @State private var showing = false
  @State private var draft = ""

  var body: some View {
    let usage = s.usage
    let limit = s.opt.tokenLimit
    let warning = limit > 0 && Double(usage.total) >= Double(limit) * 0.8
    let value = usage.total.formatted() + (usage.unknown ? "＋不明" : "")
    let ceiling = limit > 0 ? " / " + limit.formatted() : ""
    let label = showLimit ? (limit > 0 ? "上限 " + limit.formatted() : "上限なし") : ""
    Button {
      draft = String(limit)
      showing = true
    } label: {
      Text(showLimit ? value + " · " + label : value + ceiling + " トークン").monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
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

private struct AssistWebToggle: View {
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
