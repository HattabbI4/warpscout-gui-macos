import CryptoKit
import Foundation

private final class LatestRelease: URLProtocol {
  static var body = Data()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    precondition(
      request.url?.absoluteString
        == "https://api.github.com/repos/vernette/warpscout/releases/latest")
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Self.body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

// Build with Sources/Core.swift and Sources/Updates.swift. Pass a released core .tar.gz.
// The verified fixture is staged in a temporary cache, so both paths run offline.
@main struct CoreUpdateTest {
  static func checkReleaseNotes() {
    func notes(_ body: String?, english: Bool = false) -> String {
      let release = Release(
        tag_name: "v0.1.0", body: body, assets: [], draft: false, prerelease: false)
      return String(release.notes(english: english).characters)
    }
    let bilingual = """
      <!-- changelog:ru -->
      ## Что нового

      ### ✨ Новое
      - Добавлен **WarpScout**
      - Исправлен #42 в `C#`
      <!-- /changelog:ru -->
      <!-- changelog:en -->
      ## What's New
      - Update
      <!-- /changelog:en -->
      """
    precondition(
      notes(bilingual) == "Что нового\n\n✨ Новое\n• Добавлен WarpScout\n• Исправлен #42 в C#")
    precondition(notes(bilingual, english: true) == "What's New\n• Update")
    precondition(
      notes("<!-- changelog:all -->\n- General\n<!-- /changelog:all -->", english: true)
        == "• General")
    precondition(notes("First\nSecond #42") == "First\nSecond #42")
    precondition(
      notes("<details>\n<summary>Commits</summary>\n\n- [Fix](https://example.com)\n\n</details>")
        == "Commits\n• Fix")
    precondition(
      notes("1. Установите ядро.\n\n   Пояснение к **первому** шагу.\n\n2. Откройте настройки.")
        == "1. Установите ядро.\n\nПояснение к первому шагу.\n2. Откройте настройки.")
    precondition(
      notes(
        "<details open>\n<summary title=\"a > b\">Изменения</summary>\n\nИсправлено<br>Готово<BR />Конец\n\n</details>"
      )
        == "Изменения\n\nИсправлено\nГотово\nКонец")
    precondition(notes("Теги `<br>` и `<details open>`") == "Теги <br> и <details open>")
    precondition(
      notes(
        "1. Установите.\n   1. Диск.\n   2. Подтверждение.\n\n      Пояснение.\n\n2. Запустите.")
        == "1. Установите.\n    1. Диск.\n    2. Подтверждение.\n\n    Пояснение.\n2. Запустите.")
    precondition(notes("- Список\n  - Вложенный") == "• Список\n    • Вложенный")
    precondition(
      notes(
        "До\n\n| CPU | **Архив** | Версия |\n|---|---|---|\n| arm64 || 26 |\n||| Intel |\n| x86 | A<br>B ||\n\nПосле"
      )
        == "До\n\nCPU │ Архив │ Версия\narm64 │  │ 26\n │  │ Intel\nx86 │ A / B │ \n\nПосле")
    precondition(notes("    <br>\n    <summary open>").hasPrefix("<br>\n<summary open>"))
    precondition(notes("    # keep this shell comment").hasPrefix("# keep this shell comment"))
    precondition(notes(nil).isEmpty)
    print(
      "PASS release notes hide Markdown markers and preserve language, list items and literal text")
  }

  static func cachedCore(_ script: String, in directory: URL) throws -> Release.Asset {
    let fm = FileManager.default
    let source = directory.appendingPathComponent("fixture")
    let cache = directory.appendingPathComponent("Downloads")
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    try fm.createDirectory(at: cache, withIntermediateDirectories: true)
    let bin = source.appendingPathComponent("warpscout")
    try Data(script.utf8).write(to: bin)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
    let tar = Process()
    let archive = directory.appendingPathComponent("fixture.tgz")
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.arguments = ["-czf", archive.path, "-C", source.path, "warpscout"]
    try tar.run()
    tar.waitUntilExit()
    precondition(tar.terminationStatus == 0)
    let bytes = try Data(contentsOf: archive)
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    try bytes.write(to: cache.appendingPathComponent(digest))
    return Release.Asset(
      name: "core.tar.gz",
      browser_download_url: URL(string: "https://github.com/vernette/warpscout")!,
      size: bytes.count, digest: "sha256:" + digest)
  }

  static func releaseSession(tag: String, asset: Release.Asset) throws -> URLSession {
    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "amd64"
    #endif
    let name = "warpscout_" + tag + "_darwin_" + arch + ".tar.gz"
    let releaseAsset = Release.Asset(
      name: name,
      browser_download_url: URL(
        string:
          "https://github.com/vernette/warpscout/releases/download/v" + tag + "/" + name)!,
      size: asset.size, digest: asset.digest)
    LatestRelease.body = try JSONEncoder().encode(
      Release(
        tag_name: "v" + tag, body: nil, assets: [releaseAsset], draft: false, prerelease: false))
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LatestRelease.self]
    return URLSession(configuration: config)
  }

  @MainActor static func checkLatest(
    _ engine: Engine, tag: String, asset: Release.Asset, report: (String) -> Void = { _ in }
  ) async throws {
    let session = try releaseSession(tag: tag, asset: asset)
    defer { session.invalidateAndCancel() }
    try await engine.updateCore(checkLatest: true, session: session, report: report)
  }

  @MainActor static func checkManagedReplacement() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let engine = Engine(dir: dir)
    func writeCore(_ file: URL, _ command: String) throws {
      try Data(("#!/bin/sh\n" + command + "\n").utf8).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
    let asset = try cachedCore("#!/bin/sh\necho 0.17.0\n", in: dir)
    let external = dir.appendingPathComponent("external")
    try writeCore(external, "echo 0.16.0")
    try writeCore(engine.managed, "echo 0.18.0")
    try await checkLatest(Engine(dir: dir, executable: external), tag: "0.17.0", asset: asset)
    let kept = try await coreVersion(engine.managed)
    let selected = try await coreVersion(external)
    precondition(kept == "0.18.0" && selected == "0.16.0")

    try writeCore(engine.managed, "echo 0.16.0")
    var changed = false
    try await checkLatest(engine, tag: "0.17.0", asset: asset) { phase in
      if phase.hasPrefix(tr("Проверяем версию ядра…")) {
        try! writeCore(engine.managed, "echo 0.18.0")
        changed = true
      }
    }
    let afterDownload = try await coreVersion(engine.managed)
    precondition(changed && afterDownload == "0.18.0" && !engine.hasPendingCore)

    // Change the destination while its final version probe is in flight.
    let wait = dir.appendingPathComponent("wait")
    let started = dir.appendingPathComponent("started")
    try writeCore(
      engine.managed,
      """
      if test -f "${0%/*}/wait"; then
        touch "${0%/*}/started"
        while test -f "${0%/*}/wait"; do sleep 0.02; done
      fi
      echo 0.16.0
      """)
    let race = Task { @MainActor in
      try await checkLatest(engine, tag: "0.17.0", asset: asset) { phase in
        if phase.hasPrefix(tr("Проверяем версию ядра…")) { try! Data().write(to: wait) }
      }
    }
    let deadline = ContinuousClock.now + .seconds(4)
    while !FileManager.default.fileExists(atPath: started.path) {
      precondition(ContinuousClock.now < deadline, "Destination probe never started")
      try await Task.sleep(for: .milliseconds(10))
    }
    try writeCore(engine.managed, "echo 0.18.0")
    try FileManager.default.removeItem(at: wait)
    do {
      try await race.value
      preconditionFailure("Replaced a destination that changed during comparison")
    } catch {
      precondition(
        error.localizedDescription
          == tr("Штатное ядро изменилось во время проверки. Повторите проверку."))
    }
    let afterProbe = try await coreVersion(engine.managed)
    precondition(afterProbe == "0.18.0")

    try writeCore(engine.managed, "exit 1")
    let broken = try Data(contentsOf: engine.managed)
    let offer: CoreRepairOffer
    do {
      try await checkLatest(engine, tag: "0.17.0", asset: asset)
      preconditionFailure("Repaired without the user's action")
    } catch let available as CoreRepairOffer { offer = available }
    let beforeConsent = try Data(contentsOf: engine.managed)
    precondition(offer.version == "0.17.0" && offer.asset.digest == asset.digest)
    precondition(!engine.hasPendingCore && beforeConsent == broken)
    try writeCore(engine.managed, "test -f \"${0%/*}/available\" || exit 1\necho 0.18.0")
    let replacement = try Data(contentsOf: engine.managed)
    do {
      try await engine.updateCore(repair: offer) { _ in }
      preconditionFailure("An old offer replaced a different unreadable file")
    } catch is ChangedCore {}
    let keptAfterStaleOffer = try Data(contentsOf: engine.managed)
    precondition(keptAfterStaleOffer == replacement && !engine.hasPendingCore)

    // The external core is already current. Both checking and choosing the managed file must offer repair.
    try writeCore(external, "echo 0.17.0")
    _ = try await engine.selectCore(external.path)
    do {
      try await checkLatest(engine, tag: "0.17.0", asset: asset)
      preconditionFailure("The external version masked damage to the managed core")
    } catch let available as CoreRepairOffer { precondition(available.version == offer.version) }
    let session = try releaseSession(tag: "0.17.0", asset: asset)
    defer { session.invalidateAndCancel() }
    let fresh: CoreRepairOffer
    do {
      _ = try await engine.selectCore(engine.managed.path, session: session)
      preconditionFailure("Selected a damaged managed core")
    } catch let available as CoreRepairOffer { fresh = available }
    precondition(engine.binary == external && !engine.hasPendingCore)
    do {
      try await engine.updateCore(repair: fresh) { phase in
        if phase.hasPrefix(tr("Проверяем версию ядра…")) {
          try! writeCore(engine.managed, "exit 2")
        }
      }
      preconditionFailure("Accepted a file changed after the repair click")
    } catch is ChangedCore {}
    let changedDuringRepair = try String(contentsOf: engine.managed, encoding: .utf8)
    precondition(changedDuringRepair.contains("exit 2") && engine.binary == external)

    let consent: CoreRepairOffer
    do {
      _ = try await engine.selectCore("", session: session)
      preconditionFailure("Expected a fresh offer for the changed file")
    } catch let available as CoreRepairOffer { consent = available }
    try await engine.updateCore(repair: consent) { _ in }
    let repaired = try await coreVersion(engine.managed)
    precondition(repaired == consent.version && engine.binary == engine.managed)
    try writeCore(engine.managed, "echo 0.19.0")
    do {
      try await engine.updateCore(repair: consent) { _ in }
      preconditionFailure("Reused an offer after replacement")
    } catch is ChangedCore {}
    let recovered = try await coreVersion(engine.managed)
    precondition(recovered == "0.19.0")
    print(
      "PASS managed destination protected with external selection and during download; explicit repair and stale offer"
    )
  }

  @MainActor static func checkContention(in dir: URL) async throws {
    let other = Engine(dir: dir)
    let asset = try JSONDecoder().decode(
      Release.Asset.self, from: Data(contentsOf: dir.appendingPathComponent("asset.json")))
    do {
      try await other.install(asset, core: true, version: "0.18.0")
      preconditionFailure("Second process entered the installation")
    } catch {
      precondition(
        error.localizedDescription
          == tr("Другая копия WarpScout уже изменяет ядро. Повторите позже."))
    }
    do {
      _ = try await other.selectCore(other.managed.path)
      preconditionFailure("Second process could discard the pending record")
    } catch {
      precondition(
        error.localizedDescription
          == tr("Другая копия WarpScout уже изменяет ядро. Повторите позже."))
    }
  }

  @MainActor static func checkConcurrentCancel() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: dir) }
    let engine = Engine(dir: dir)
    try Data("#!/bin/sh\necho 0.16.0\n".utf8).write(to: engine.managed)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: engine.managed.path)
    let held = try cachedCore(
      "#!/bin/sh\ntouch \"${0%/*}/../started\"\nexec /bin/sleep 30\n", in: dir)
    let contender = try cachedCore("#!/bin/sh\necho 0.18.0\n", in: dir)
    try JSONEncoder().encode(contender).write(to: dir.appendingPathComponent("asset.json"))
    let first = Task { try await engine.install(held, core: true, version: "0.17.0") }
    let deadline = ContinuousClock.now + .seconds(4)
    while !fm.fileExists(atPath: dir.appendingPathComponent("started").path) {
      precondition(ContinuousClock.now < deadline, "First installer never started")
      try await Task.sleep(for: .milliseconds(10))
    }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--contend", dir.path]
    try child.run()
    await Task.detached { child.waitUntilExit() }.value
    precondition(child.terminationStatus == 0)
    first.cancel()
    do {
      try await first.value
      preconditionFailure("First install ignored cancellation")
    } catch is CancellationError {}
    let reopened = Engine(dir: dir)
    precondition(!reopened.hasPendingCore)
    let session = try releaseSession(tag: "0.18.0", asset: contender)
    defer { session.invalidateAndCancel() }
    try await reopened.updateCore(onLaunch: true, session: session) { _ in
      preconditionFailure("An outdated startup decision started a new update")
    }
    let version = try await coreVersion(reopened.managed)
    precondition(version == "0.16.0")
    try await reopened.install(contender, core: true, version: "0.18.0")
    let next = try await coreVersion(reopened.managed)
    precondition(next == "0.18.0")
    print("PASS cross-process contention, cancellation, restart and subsequent installation")
  }

  @MainActor static func checkCancelledInstall() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let engine = Engine(dir: dir)
    try Data("#!/bin/sh\necho 0.16.0\n".utf8).write(to: engine.managed)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: engine.managed.path)
    let asset = try cachedCore("#!/bin/sh\necho 0.17.0\n", in: dir)
    do {
      try await Task { @MainActor in
        try await engine.install(asset, core: true, version: "0.17.0") { phase in
          if phase == "Проверяем версию ядра…" { withUnsafeCurrentTask { $0?.cancel() } }
        }
      }.value
      preconditionFailure("Fresh installation ignored cancellation")
    } catch is CancellationError {}
    let reopened = Engine(dir: dir)
    precondition(!reopened.hasPendingCore && !reopened.needsCoreDownload)
    let installed = try await coreVersion(reopened.managed)
    precondition(installed == "0.16.0")
    let blocked = try cachedCore("#!/bin/sh\nkill -KILL $$\n", in: dir)
    do {
      try await reopened.install(blocked, core: true, version: "0.17.0")
      preconditionFailure("Expected a blocked core")
    } catch CoreLaunchIssue.signal(SIGKILL) {}
    precondition(blocked.digest != asset.digest)
    try await checkLatest(reopened, tag: "0.17.0", asset: asset)
    let republished = try await coreVersion(reopened.managed)
    precondition(republished == "0.17.0" && !reopened.hasPendingCore)
    print(
      "PASS cancelled new update stays cancelled; republished archive with a different SHA installs"
    )
  }

  @MainActor static func checkBlockedCore() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let engine = Engine(dir: dir)
    let foreign = dir.appendingPathComponent("PendingCore")
    let report = Data("existing user report".utf8)
    try report.write(to: foreign)
    precondition(!engine.hasPendingCore)
    // An ordinary SIGKILL must report its signal even when the binary has no quarantine attribute.
    let asset = try cachedCore(
      """
      #!/bin/sh
      if test -f "${0%/*}/../hold"; then
        touch "${0%/*}/../started"
        exec /bin/sleep 30
      fi
      test -f "${0%/*}/../approved" || test -f "${0%/*}/approved" || kill -KILL $$
      echo 0.17.0
      """, in: dir)
    do {
      try await engine.install(asset, core: true, version: "0.17.0")
      preconditionFailure("Blocked core installed")
    } catch CoreLaunchIssue.signal(SIGKILL) {}
    precondition(
      engine.hasPendingCore && !FileManager.default.fileExists(atPath: engine.managed.path))
    let reopened = Engine(dir: dir)
    do {
      try await reopened.updateCore { _ in }
      preconditionFailure("Still-blocked core installed")
    } catch CoreLaunchIssue.signal(SIGKILL) {}
    precondition(!FileManager.default.fileExists(atPath: reopened.managed.path))
    let fm = FileManager.default
    let stagedDir = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first {
      UUID(uuidString: $0.lastPathComponent) != nil
    }!
    let stagedFile = stagedDir.appendingPathComponent("warpscout")
    let unrelated = stagedDir.appendingPathComponent("notes.txt")
    try report.write(to: unrelated)
    let before = try fm.attributesOfItem(atPath: stagedFile.path)[.systemFileNumber] as! NSNumber
    for oldRecord in [false, true] {
      if oldRecord {
        let key = "pendingCore:" + dir.resolvingSymlinksInPath().path
        var record =
          try JSONSerialization.jsonObject(with: UserDefaults.standard.data(forKey: key)!)
          as! [String: Any]
        record.removeValue(forKey: "archiveDigest")
        UserDefaults.standard.set(try JSONSerialization.data(withJSONObject: record), forKey: key)
      }
      do {
        try await checkLatest(reopened, tag: "0.17.0", asset: asset)
        preconditionFailure("Still-blocked core installed")
      } catch CoreLaunchIssue.signal(SIGKILL) {}
      let sameFile =
        try fm.attributesOfItem(atPath: stagedFile.path)[.systemFileNumber] as! NSNumber
      precondition(before == sameFile && reopened.hasPendingCore)
    }
    let hold = dir.appendingPathComponent("hold")
    try Data().write(to: hold)
    let retry = Task { try await reopened.updateCore { _ in } }
    let deadline = ContinuousClock.now + .seconds(4)
    while !fm.fileExists(atPath: dir.appendingPathComponent("started").path) {
      precondition(ContinuousClock.now < deadline, "Retry never started")
      try await Task.sleep(for: .milliseconds(10))
    }
    retry.cancel()
    do {
      try await retry.value
      preconditionFailure("Retry ignored cancellation")
    } catch is CancellationError {}
    let after = try fm.attributesOfItem(atPath: stagedFile.path)[.systemFileNumber] as! NSNumber
    precondition(before == after && reopened.hasPendingCore)
    try fm.removeItem(at: hold)
    try Data().write(to: dir.appendingPathComponent("approved"))
    try await reopened.updateCore { _ in }
    let version = try await coreVersion(reopened.managed)
    precondition(version == "0.17.0" && !reopened.hasPendingCore && !reopened.needsCoreDownload)
    let survivingReport = try Data(contentsOf: foreign)
    let survivingNotes = try Data(contentsOf: unrelated)
    precondition(survivingReport == report && survivingNotes == report)

    let replaced = Engine(dir: dir.appendingPathComponent("replaced"))
    let stopped = try cachedCore("#!/bin/sh\nkill -KILL $$\n", in: replaced.dir)
    do {
      try await replaced.install(stopped, core: true, version: "0.17.0")
      preconditionFailure("Expected a pending core")
    } catch CoreLaunchIssue.signal(SIGKILL) {}
    let owned = try fm.contentsOfDirectory(at: replaced.dir, includingPropertiesForKeys: nil).first
    {
      UUID(uuidString: $0.lastPathComponent) != nil
    }!
    let userFile = owned.appendingPathComponent("warpscout")
    try report.write(to: userFile, options: .atomic)
    do {
      try await replaced.updateCore { _ in }
      preconditionFailure("Accepted an unrecognized file")
    } catch { precondition(!replaced.hasPendingCore) }
    let preserved = try Data(contentsOf: userFile)
    precondition(preserved == report)

    try fm.removeItem(at: dir.appendingPathComponent("approved"))
    for requestLatest in [false, true] {
      do {
        try await engine.install(asset, core: true, version: "0.17.0")
        preconditionFailure("Blocked core installed")
      } catch CoreLaunchIssue.signal(SIGKILL) {}
      if requestLatest {
        let fresh = try cachedCore("#!/bin/sh\necho 0.19.0\n", in: dir)
        try await checkLatest(engine, tag: "0.19.0", asset: fresh)
      } else {
        let installedScript = "#!/bin/sh\ntest -f \"${0%/*}/can-report\" || exit 1\necho 0.18.0\n"
        try installedScript.write(to: engine.managed, atomically: false, encoding: .utf8)
        let approved = dir.appendingPathComponent("approved")
        try Data().write(to: approved)
        do {
          try await engine.updateCore { _ in }
          preconditionFailure("Replaced a core whose version was unknown")
        } catch { precondition(engine.hasPendingCore) }
        do {
          try await checkLatest(engine, tag: "0.17.0", asset: asset)
          preconditionFailure("Checking the latest release replaced an unreadable core")
        } catch {
          precondition(error.localizedDescription.contains("v0.17.0") && engine.hasPendingCore)
        }
        let retained = try String(contentsOf: engine.managed, encoding: .utf8)
        precondition(retained == installedScript)
        try Data().write(to: dir.appendingPathComponent("can-report"))
        try fm.removeItem(at: approved)
        try await engine.updateCore { _ in }
      }
      let active = try await coreVersion(engine.managed)
      precondition(active == (requestLatest ? "0.19.0" : "0.18.0") && !engine.hasPendingCore)
    }
    print(
      "PASS installer ownership, cancelled offline retry, signal diagnostic, downgrade prevention and fresh release"
    )
  }

  @MainActor static func main() async throws {
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--contend" {
      try await checkContention(
        in: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
      return
    }
    checkReleaseNotes()
    guard CommandLine.arguments.count == 2 else { throw Failure("Expected a core tar.gz fixture") }
    for (installed, needsUpdate) in [
      ("0.17.0-beta.1", true), ("0.17.0-rc.1+build.3", true), ("0.17.0", false),
      ("0.17.0+local-test", false), ("0.16.99", true), ("0.9.20", true),
      ("0.18.0-beta.1", false), ("0.17.1", false), ("dev", true), ("", true),
    ] {
      precondition(
        needsStableCoreUpdate(installed: installed, stable: "0.17.0") == needsUpdate, installed)
    }
    print("PASS stable release comparison for beta, RC, build metadata, older and newer versions")
    try await checkManagedReplacement()
    try await checkConcurrentCancel()
    try await checkCancelledInstall()
    try await checkBlockedCore()
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let asset = Release.Asset(
      name: "core.tar.gz",
      browser_download_url: URL(string: "https://github.com/vernette/warpscout")!, size: data.count,
      digest: "sha256:" + hash)
    let signer = Curve25519.Signing.PrivateKey()
    let signed = try signer.signature(for: data)
    let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
    try verifyPublisher(
      archive: fixture, signature: signed, key: signer.publicKey.rawRepresentation)
    for invalid in [
      try Curve25519.Signing.PrivateKey().signature(for: data),
      try signer.signature(for: data + Data([1])), Data(),
    ] {
      do {
        try verifyPublisher(
          archive: fixture, signature: invalid, key: signer.publicKey.rawRepresentation)
        preconditionFailure("Accepted invalid publisher signature")
      } catch {}
    }
    print(
      "PASS publisher verification: correct signer, other signer, modified archive, missing signature"
    )
    for cancel in [true, false] {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: dir) }
      let engine = Engine(dir: dir)
      precondition(engine.coreURL(selectedPath: nil) == engine.managed)
      precondition(
        engine.coreURL(
          selectedPath: dir.appendingPathComponent("Old.app/Contents/MacOS/warpscout-core").path)
          == engine.managed)
      let manual = dir.appendingPathComponent("custom-core")
      precondition(engine.coreURL(selectedPath: manual.path) == manual)
      precondition(engine.needsCoreDownload)
      let cache = dir.appendingPathComponent("Downloads")
      try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
      try data.write(to: cache.appendingPathComponent(hash))
      var phases: [String] = []
      let operation = Task { @MainActor in
        try await engine.install(asset, core: true, version: "0.17.0") { phase in
          precondition(engine.updating)
          phases.append(phase)
          if cancel && phase == "Устанавливаем обновление…" {
            withUnsafeCurrentTask { $0?.cancel() }
          }
        }
      }
      do {
        try await operation.value
        precondition(!cancel)
      } catch is CancellationError { precondition(cancel) }
      precondition(
        phases == ["Проверяем архив…", "Устанавливаем обновление…"]
          + (cancel ? [] : ["Проверяем версию ядра…"]))
      precondition(!engine.updating)
      precondition(FileManager.default.isExecutableFile(atPath: engine.managed.path) == !cancel)
      precondition(engine.needsCoreDownload == cancel)
      if !cancel {
        let installed = try Data(contentsOf: engine.managed)
        do {
          try await engine.install(asset, core: true, version: "0.17.1")
          preconditionFailure("Accepted incorrect core version")
        } catch {}
        let suite = "warpscout-core-selection-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let good = try await engine.selectCore(engine.managed.path, defaults: defaults)
        precondition(good == "0.17.0")
        for wrong in ["/usr/bin/true", "/bin/echo", "/bin/false"] {
          do {
            _ = try await engine.selectCore(wrong, defaults: defaults)
            preconditionFailure("Invalid core selected")
          } catch {}
          precondition(defaults.string(forKey: "core") == engine.managed.path)
        }
        let auto = try await engine.selectCore("", defaults: defaults)
        precondition(auto == good && defaults.string(forKey: "core") == nil)
        print("PASS manual core selection, rollback of invalid selection, and automatic selection")
        let wrongVersionResult = try Data(contentsOf: engine.managed)
        precondition(wrongVersionResult == installed)
        for contents in [
          "not an executable", "#!/bin/sh\nexit 7\n", "#!/bin/sh\nexec /bin/sleep 30\n",
        ] {
          let invalid = try cachedCore(contents, in: dir)
          do {
            try await engine.install(invalid, core: true, version: "0.17.0")
            preconditionFailure("Installed broken executable")
          } catch { precondition(!(error is CoreLaunchIssue) && !engine.hasPendingCore) }
          let failedLaunchResult = try Data(contentsOf: engine.managed)
          precondition(failedLaunchResult == installed)
        }
        print(
          "PASS invalid executable, timeout, nonzero exit and wrong version preserve working core")
      }
      print(
        cancel ? "PASS cancellation before replacing the core" : "PASS staged core installation")
    }
  }
}
