import Foundation

struct SpeechModel: Identifiable, Equatable, Sendable {
  let file: String
  let name: String
  let detail: String
  let bytes: Int64
  let sha256: String
  var id: String { file }
  var japanese: Bool { file.contains("kotoba-whisper") }
  var url: URL {
    let repo =
      japanese
      ? "kotoba-tech/kotoba-whisper-v2.0-ggml/resolve/e3a0cf6a62b95911703cfb97d819292e058f12c3"
      : "ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1"
    return URL(string: "https://huggingface.co/\(repo)/\(file)")!
  }
  var size: String { Self.pretty(bytes) }
  static func pretty(_ bytes: Int64) -> String {
    if bytes >= 1_000_000_000 { return String(format: "%.2f GB", Double(bytes) / 1e9) }
    return String(format: "%.0f MB", Double(bytes) / 1e6)
  }
  static let catalog: [SpeechModel] = [
    SpeechModel(
      file: "ggml-kotoba-whisper-v2.0-q5_0.bin", name: "Kotoba-Whisper v2.0 · 軽量版",
      detail: "日本語専用 · まず試すならこちら",
      bytes: 537_819_875, sha256: "4a3b92192b5d3578ff854a5876213e2e27af0c2d357492c2d14271e82c303658"
    ),
    SpeechModel(
      file: "ggml-kotoba-whisper-v2.0.bin", name: "Kotoba-Whisper v2.0", detail: "日本語専用 · 通常版",
      bytes: 1_519_521_155,
      sha256: "eff70a8a236e731abba774ba71e1f6d0fce53302137208c32207e694e0bf4546"),
    SpeechModel(
      file: "ggml-large-v3-turbo.bin", name: "Whisper Large v3 Turbo", detail: "多言語 · 従来の標準モデル",
      bytes: 1_624_555_275,
      sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
    SpeechModel(
      file: "ggml-large-v3-turbo-q5_0.bin", name: "Whisper Large v3 Turbo · 軽量版",
      detail: "多言語 · 保存容量を抑えた Q5 版",
      bytes: 574_041_195, sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    ),
    SpeechModel(
      file: "ggml-large-v3.bin", name: "Whisper Large v3", detail: "多言語 · 処理負荷が高い通常版",
      bytes: 3_095_033_483,
      sha256: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),
    SpeechModel(
      file: "ggml-medium.bin", name: "Whisper Medium", detail: "多言語 · 中規模の通常版",
      bytes: 1_533_763_059,
      sha256: "6c14d5adee5f86394037b4e4e8b59f1673b6cee10e3cf0b11bbdbee79c156208"),
    SpeechModel(
      file: "ggml-small.bin", name: "Whisper Small", detail: "多言語 · 小型モデル",
      bytes: 487_601_967, sha256: "1be3a9b2063867b937e64e2ec7483364a79917e157fa98c5d94b5c1fffea987b"
    ),
    SpeechModel(
      file: "ggml-base.bin", name: "Whisper Base", detail: "多言語 · 処理負荷を抑えたいとき",
      bytes: 147_951_465, sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"
    ),
    SpeechModel(
      file: "ggml-tiny.bin", name: "Whisper Tiny", detail: "多言語 · 最小構成の動作確認用",
      bytes: 77_691_713, sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"),
  ]
  static func entry(_ path: String) -> SpeechModel? {
    let file = URL(fileURLWithPath: path).lastPathComponent
    return catalog.first { $0.file == file }
  }
}

struct ModelLibrary: Sendable {
  let folder: URL
  let shared: URL
  init(
    folder: URL = home.appendingPathComponent(
      "Library/Application Support/Readalong/Models", isDirectory: true),
    shared: URL = home.appendingPathComponent(
      "Library/Application Support/Amical/models", isDirectory: true)
  ) {
    self.folder = folder
    self.shared = shared
  }
  func target(_ item: SpeechModel) -> URL { folder.appendingPathComponent(item.file) }
  func locate(_ item: SpeechModel, selected: String, other: [String]) -> URL? {
    let matches = ([selected] + other).filter {
      URL(fileURLWithPath: $0).lastPathComponent == item.file
    }
    let urls =
      matches.map { URL(fileURLWithPath: $0) } + [
        target(item), shared.appendingPathComponent(item.file),
      ]
    return urls.first { url in
      guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        info.isRegularFile == true, info.fileSize == Int(item.bytes)
      else { return false }
      return fs.isReadableFile(atPath: url.path)
    }
  }

  // Custom files stay where the user put them. Validate the Whisper GGML header
  // before switching and check known downloads for obvious truncation.
  static func validate(_ file: URL) throws {
    guard file.isFileURL, file.pathExtension.lowercased() == "bin",
      let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      info.isRegularFile == true, let size = info.fileSize, size > 48,
      let input = try? FileHandle(forReadingFrom: file)
    else { throw Problem("読み取り可能な Whisper の .bin ファイルを選んでください。") }
    defer { try? input.close() }
    let header = try input.read(upToCount: 48) ?? Data()
    guard header.count == 48, header.prefix(4) == Data([0x6c, 0x6d, 0x67, 0x67]) else {
      throw Problem("whisper.cpp の GGML 形式を確認できません。")
    }
    if let known = SpeechModel.entry(file.path), known.bytes != size {
      throw Problem("このモデルの容量が配布元と一致しません。ファイルを確認してください。")
    }
  }
}
