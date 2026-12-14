import Foundation

@main struct Check {
  static func main() {
    do {
      let folder = URL(fileURLWithPath: CommandLine.arguments[1])
      let installed = URL(fileURLWithPath: CommandLine.arguments[2])
      let source = UpdateSource.local(folder)
      let release = try Release.read(source.manifest())
      guard Release.digest(try source.archive()) == release.sha256 else {
        throw Problem("更新ファイルが破損しています。")
      }
      if fs.fileExists(atPath: installed.path), try Upgrade.info(installed).build > release.build {
        throw Problem("古いビルドは配布できません。")
      }
      let child = Child()
      _ = try child.run(
        "/usr/bin/ditto",
        [
          "-x", "-k", "--norsrc", "--noextattr",
          folder.appendingPathComponent("Readalong.zip").path, folder.path,
        ], cwd: folder, local: true)
      let app = folder.appendingPathComponent("Readalong.app")
      let checked = try Upgrade.info(app)
      guard checked.version == release.version, checked.build == release.build,
        fs.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/ReadalongASR").path),
        checked.build < 9 || fs.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/ReadalongCapture").path)
      else { throw Problem("配布版の内容が一致しません。") }
      _ = try child.run(
        "/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path], cwd: folder, local: true)
      print("Readalong \(release.version) (\(release.build)) OK")
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(1)
    }
  }
}
