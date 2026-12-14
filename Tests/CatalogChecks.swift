import Foundation

enum CatalogChecks {
  @MainActor static func run(in root: URL) throws {
    let catalog = SpeechModel.catalog
    precondition(
      Set(catalog.map(\.id)).count == catalog.count && catalog.filter(\.japanese).count == 2)
    for item in catalog {
      precondition(
        item.url.lastPathComponent == item.file
          && item.url.pathComponents.dropLast().last?.count == 40)
      precondition(ModelDownload.allowed(item.url, redirect: false))
      precondition(item.sha256.count == 64 && item.sha256.allSatisfy(\.isHexDigit))
      precondition(item.bytes > 0 && !item.name.isEmpty && !item.size.isEmpty)
    }
    var config = Options()
    config.language = "en"
    let shared = root.appendingPathComponent("Amical")
    let lib = ModelLibrary(folder: root.appendingPathComponent("Models"), shared: shared)
    try privateFolder(shared)
    let item = catalog.first(where: \.japanese)!
    config.selectSpeechModel(lib.target(item))
    precondition(config.japaneseOnly && config.language == "ja")
    let sample = SpeechModel(file: "demo.bin", name: "demo", detail: "", bytes: 80, sha256: "")
    let reusable = shared.appendingPathComponent(sample.file)
    var fixture = Data([0x6c, 0x6d, 0x67, 0x67])
    fixture.append(Data(repeating: 0, count: 76))
    try fixture.write(to: reusable)
    try ModelLibrary.validate(reusable)
    precondition(lib.locate(sample, selected: "", other: [])?.path == reusable.path)
    let bad = root.appendingPathComponent("not-a-model.bin")
    try Data(repeating: 0, count: 80).write(to: bad)
    do {
      try ModelLibrary.validate(bad)
      preconditionFailure("bad GGML accepted")
    } catch is Problem {}
    try privateFolder(lib.folder)
    try ModelDownload.ensureSpace(bytes: item.bytes, available: nil)
    try ModelDownload.ensureSpace(bytes: item.bytes, available: item.bytes + 64_000_000)
    for capacity in [0, item.bytes, item.bytes + 63_999_999] {
      do {
        try ModelDownload.ensureSpace(bytes: item.bytes, available: capacity)
        preconditionFailure("insufficient capacity accepted")
      } catch is Problem {}
    }
    try fixture.write(to: lib.target(item))
    precondition(lib.locate(item, selected: config.model, other: []) == nil)
    do {
      try ModelLibrary.validate(lib.target(item))
      preconditionFailure("truncated download accepted")
    } catch is Problem {}
    config.selectSpeechModel(reusable)
    precondition(!config.japaneseOnly && config.language == "ja")
    let studio = Studio()
    studio.fetchingModel = true
    precondition(studio.locked)
    print(
      "PASS: model catalog URLs, Japanese setting, local reuse, invalid/truncated files, download lock"
    )
  }
}
