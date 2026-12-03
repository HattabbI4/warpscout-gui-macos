import AppKit
import CryptoKit

struct Release: Codable, Identifiable {
  struct Asset: Codable {
    let name: String
    let browser_download_url: URL
    let size: Int
    let digest: String?
  }
  let tag_name: String, body: String?, assets: [Asset], draft: Bool, prerelease: Bool
  var id: String { tag_name }
  func notes(english: Bool) -> AttributedString {
    var text = body ?? ""
    for language in english ? ["en", "all", "ru"] : ["ru", "all", "en"] {
      if let start = text.range(of: "<!-- changelog:" + language + " -->"),
        let end = text.range(
          of: "<!-- /changelog:" + language + " -->", range: start.upperBound..<text.endIndex)
      {
        text = String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(
          in: .whitespacesAndNewlines)
        break
      }
    }
    guard let markdown = try? AttributedString(markdown: text) else {
      return AttributedString(text)
    }
    var result = AttributedString()
    var previousBlock: PresentationIntent?
    var tableID: Int?
    var rows: [[AttributedString]] = []
    func finishTable() {
      guard !rows.isEmpty else { return }
      if !result.characters.isEmpty { result += AttributedString("\n\n") }
      for (index, row) in rows.enumerated() {
        if index > 0 { result += AttributedString("\n") }
        for (column, cell) in row.enumerated() {
          if column > 0 { result += AttributedString(" │ ") }
          result += cell
        }
      }
      rows.removeAll()
      tableID = nil
    }
    for run in markdown.runs {
      let block = run.presentationIntent
      let components = block?.components ?? []
      let column: Int?
      if case .tableCell(let index) = components.first?.kind {
        column = index
      } else {
        column = nil
      }
      var part = AttributedString(markdown[run.range])
      let inline = run.inlinePresentationIntent
      if inline?.contains(.blockHTML) == true || inline?.contains(.inlineHTML) == true {
        let tagEnd = #"(?:\s+(?:"[^"]*"|'[^']*'|[^"'>])*)?/?>"#
        let visible = String(part.characters).replacingOccurrences(
          of: #"(?is)<!--.*?-->|</?(?:details|summary)"# + tagEnd, with: "",
          options: .regularExpression)
        guard !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
        part = AttributedString(
          visible.trimmingCharacters(in: .newlines).replacingOccurrences(
            of: "(?i)<br" + tagEnd, with: column == nil ? "\n" : " / ", options: .regularExpression)
        )
      }
      if inline?.contains(.softBreak) == true {
        part = AttributedString(column == nil ? "\n" : " ")
      }
      if let column, components.count >= 3,
        case .table(let columns) = components[2].kind
      {
        if tableID != components[2].identity {
          finishTable()
          tableID = components[2].identity
        }
        let row: Int
        if case .tableRow(let index) = components[1].kind { row = index } else { row = 0 }
        while rows.count <= row {
          rows.append(Array(repeating: AttributedString(), count: columns.count))
        }
        rows[row][column] += part
        previousBlock = block
        continue
      }
      finishTable()
      if block != previousBlock {
        var marker = ""
        var indent = ""
        for (item, list) in zip(components, components.dropFirst()) {
          if case .listItem(let ordinal) = item.kind {
            let depth = components.filter { $0.kind == .orderedList || $0.kind == .unorderedList }
              .count
            indent = String(repeating: "    ", count: max(0, depth - 1))
            if previousBlock?.components.contains(item) != true {
              marker = list.kind == .orderedList ? "\(ordinal). " : "• "
            }
            break
          }
        }
        if !result.characters.isEmpty { result += AttributedString(marker.isEmpty ? "\n\n" : "\n") }
        result += AttributedString(indent + marker)
        previousBlock = block
      }
      result += part
    }
    finishTable()
    return result
  }
  #if arch(arm64)
    static let guiName = "WarpScout-macOS-arm64.zip"
    static let cpuType = NSNumber(value: CPU_TYPE_ARM64)
  #elseif arch(x86_64)
    static let guiName = "WarpScout-macOS-x86_64.zip"
    static let cpuType = NSNumber(value: CPU_TYPE_X86_64)
  #endif
  var gui: Asset? { assets.first { $0.name == Self.guiName } }
  var signature: Asset? {
    guard let zip = gui else { return nil }
    return assets.first { $0.name == zip.name + ".sig" }
  }
}
extension Release {
  fileprivate var coreVersionTag: String { String(tag_name.drop(while: { $0 == "v" })) }

  fileprivate func coreAsset() throws -> Asset {
    #if arch(arm64)
      let arch = "arm64"
    #else
      let arch = "amd64"
    #endif
    guard
      let asset = assets.first(where: {
        $0.name == "warpscout_" + coreVersionTag + "_darwin_" + arch + ".tar.gz"
      }),
      asset.browser_download_url.path == "/vernette/warpscout/releases/download/" + tag_name
        + "/" + asset.name
    else { throw Failure(tr("Нет сборки macOS")) }
    return asset
  }
}

// GitHub candidates are stable X.Y.Z tags. A prerelease of that same version still needs an update.
func needsStableCoreUpdate(installed: String, stable: String) -> Bool {
  let version = installed.prefix { $0 != "+" }
  let base = version.prefix { $0 != "-" }
  guard base.first?.isNumber == true else { return true }
  switch String(base).compare(stable, options: .numeric) {
  case .orderedAscending: return true
  case .orderedDescending: return false
  case .orderedSame: return base != version
  }
}
struct CoreRepairOffer: LocalizedError {
  let version: String
  let asset: Release.Asset
  let cause: Error
  fileprivate let destination: CoreFileStamp?

  fileprivate func validate(_ file: URL) throws {
    guard try CoreFileStamp(file) == destination else { throw ChangedCore() }
  }

  var errorDescription: String? {
    tr("Последний релиз") + " · v" + version + "\n"
      + tr("Автоматическая замена отложена.") + " " + cause.localizedDescription
  }
}

struct ChangedCore: LocalizedError {
  var errorDescription: String? {
    tr("Штатное ядро изменилось во время проверки. Повторите проверку.")
  }
}

// Track both the directory entry being replaced and the executable that answered the version probe.
private struct CoreFileStamp: Equatable {
  private struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t
    let seconds: Int
    let nanos: Int

    init(_ info: stat) {
      device = info.st_dev
      inode = info.st_ino
      seconds = info.st_ctimespec.tv_sec
      nanos = info.st_ctimespec.tv_nsec
    }
  }
  private let entry: Identity
  private var target: Identity?

  init?(_ file: URL) throws {
    var info = stat()
    guard lstat(file.path, &info) == 0 else {
      if errno == ENOENT { return nil }
      throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    entry = Identity(info)
    if info.st_mode & S_IFMT == S_IFLNK {
      if stat(file.path, &info) == 0 {
        target = Identity(info)
      } else if errno != ENOENT {
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
      }
    }
  }
}

private struct PendingCore: Codable {
  let directory: UUID
  let version: String
  let digest: Data
  var archiveDigest: String?

  func file(in root: URL) -> URL {
    root.appendingPathComponent(directory.uuidString, isDirectory: true).appendingPathComponent(
      "warpscout")
  }

  func matchesFile(in root: URL) -> Bool { (try? Self.checksum(file(in: root))) == digest }

  static func checksum(_ file: URL) throws -> Data {
    let parent = try file.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey])
    let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    guard parent.isSymbolicLink == false, attributes.isRegularFile == true,
      attributes.isSymbolicLink == false
    else { throw Failure(tr("Файл ожидающего ядра изменился. Проверьте обновления.")) }
    return Data(SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)))
  }
}

@MainActor extension Engine {
  private var pendingKey: String { "pendingCore:" + dir.resolvingSymlinksInPath().path }
  private var pendingCore: PendingCore? {
    guard let record = UserDefaults.standard.data(forKey: pendingKey) else { return nil }
    return try? JSONDecoder().decode(PendingCore.self, from: record)
  }
  var hasPendingCore: Bool { pendingCore != nil }

  private func upToDateVersion(for candidate: String) async throws -> String? {
    let selected = binary
    var current: String?
    for file in selected == managed ? [managed] : [selected, managed] {
      guard try CoreFileStamp(file) != nil else { continue }
      let installed = try await coreVersion(file)
      try Task.checkCancellation()
      if !needsStableCoreUpdate(installed: installed, stable: candidate) { current = installed }
    }
    return current
  }

  private func discard(_ candidate: PendingCore) {
    if pendingCore?.directory == candidate.directory {
      UserDefaults.standard.removeObject(forKey: pendingKey)
    }
    let file = candidate.file(in: dir)
    if candidate.matchesFile(in: dir) { unlink(file.path) }
    // Leave unrelated files in place, even if they were added to our staging directory.
    rmdir(file.deletingLastPathComponent().path)
  }

  func selectCore(_ path: String, defaults: UserDefaults = .standard, session: URLSession = .shared)
    async throws -> String
  {
    let lock = try beginUpdate()
    defer { endUpdate(lock) }
    let file = path.isEmpty ? managed : URL(fileURLWithPath: path)
    guard path.isEmpty || path.hasPrefix("/") else {
      throw Failure(tr("Выберите исполняемый файл warpscout."))
    }
    if let pendingCore,
      file.resolvingSymlinksInPath() == pendingCore.file(in: dir).resolvingSymlinksInPath()
    {
      try await activatePendingCore(pendingCore, compareInstalled: true, defaults: defaults)
      return try await coreVersion(coreURL(selectedPath: defaults.string(forKey: "core")))
    }
    let selectingManaged = file.standardizedFileURL == managed.standardizedFileURL
    let stamp = selectingManaged ? try CoreFileStamp(managed) : nil
    let validated: String
    do {
      var directory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: file.path, isDirectory: &directory),
        !directory.boolValue, FileManager.default.isExecutableFile(atPath: file.path)
      else { throw Failure(tr("Выберите исполняемый файл warpscout.")) }
      validated = try await coreVersion(file)
    } catch {
      try Task.checkCancellation()
      guard selectingManaged else { throw error }
      let cause = error
      let release: Release
      do { release = try await latestCoreRelease(session) } catch {
        try Task.checkCancellation()
        throw Failure(cause.localizedDescription + "\n" + error.localizedDescription)
      }
      throw try repairOffer(for: release, stamp: stamp, cause: cause)
    }
    try Task.checkCancellation()
    if let pendingCore { discard(pendingCore) }
    if path.isEmpty {
      defaults.removeObject(forKey: "core")
    } else {
      defaults.set(file.path, forKey: "core")
    }
    return validated
  }
  func releases(_ repo: String) async throws -> [Release] {
    guard repo.range(of: "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", options: .regularExpression) != nil
    else { throw Failure("Укажите GitHub-репозиторий в формате owner/repo") }
    let (data, response) = try await URLSession.shared.data(
      from: URL(string: "https://api.github.com/repos/" + repo + "/releases?per_page=100")!)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure("GitHub HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
    }
    return try JSONDecoder().decode([Release].self, from: data).filter {
      !$0.draft && !$0.prerelease
    }
  }
  private func latestCoreRelease(_ session: URLSession) async throws -> Release {
    let (data, response) = try await session.data(
      from: URL(string: "https://api.github.com/repos/vernette/warpscout/releases/latest")!)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw Failure("GitHub HTTP " + String((response as? HTTPURLResponse)?.statusCode ?? 0))
    }
    let release = try JSONDecoder().decode(Release.self, from: data)
    let tag = release.coreVersionTag
    guard !release.draft, !release.prerelease,
      tag.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    else { throw Failure(tr("Нет сборки macOS")) }
    try Task.checkCancellation()
    return release
  }
  private func repairOffer(for release: Release, stamp: CoreFileStamp?, cause: Error) throws
    -> CoreRepairOffer
  {
    let offer = CoreRepairOffer(
      version: release.coreVersionTag, asset: try release.coreAsset(), cause: cause,
      destination: stamp)
    try offer.validate(managed)
    return offer
  }

  func updateCore(
    checkLatest: Bool = false, onLaunch: Bool = false, repair: CoreRepairOffer? = nil,
    session: URLSession = .shared,
    report: (String) -> Void
  ) async throws {
    let lock = try beginUpdate()
    defer { endUpdate(lock) }
    // Another copy may have cancelled the pending install since the window appeared.
    if onLaunch && !hasPendingCore && !needsCoreDownload { return }
    if let repair {
      try repair.validate(managed)
      try await installLocked(repair.asset, core: true, version: repair.version, repair: repair) {
        report(tr($0) + " · " + repair.version)
      }
      report(tr("Проверка завершена"))
      return
    }
    if !checkLatest, let pendingCore {
      report(tr("Проверяем версию ядра…"))
      try await activatePendingCore(pendingCore, compareInstalled: true)
      report(tr("Проверка завершена"))
      return
    }
    report(tr("Проверяем релизы…"))
    let release = try await latestCoreRelease(session)
    let tag = release.coreVersionTag
    let stamp = try CoreFileStamp(managed)
    do {
      if let installed = try await upToDateVersion(for: tag) {
        if let pendingCore,
          !needsStableCoreUpdate(installed: installed, stable: pendingCore.version)
        {
          discard(pendingCore)
        }
        report(tr("Установлена актуальная версия"))
        return
      }
    } catch {
      try Task.checkCancellation()
      throw try repairOffer(for: release, stamp: stamp, cause: error)
    }
    try await installLocked(release.coreAsset(), core: true, version: tag) {
      report(tr($0) + " · " + tag)
    }
    report(tr("Проверка завершена"))
  }
  func archive(_ asset: Release.Asset, report: (String) -> Void = { _ in }) async throws -> URL {
    guard let digest = asset.digest,
      digest.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil,
      asset.browser_download_url.scheme == "https", asset.browser_download_url.host == "github.com"
    else { throw Failure("Релиз без SHA-256") }
    let folder = dir.appendingPathComponent("Downloads")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stored = folder.appendingPathComponent(String(digest.dropFirst(7)))
    if let bytes = try? Data(contentsOf: stored, options: .mappedIfSafe), bytes.count == asset.size,
      SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest.dropFirst(7)
    {
      return stored
    }
    report("Скачиваем обновление…")
    let (url, response) = try await URLSession.shared.download(from: asset.browser_download_url)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw Failure("Ошибка загрузки релиза")
    }
    report("Проверяем SHA-256…")
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard asset.size == data.count, asset.digest == "sha256:" + hash else {
      throw Failure("SHA-256 или размер файла не совпадает")
    }
    try Task.checkCancellation()
    try data.write(to: stored, options: .atomic)
    return stored
  }
  func checkPublisher(asset: Release.Asset, archiveURL: URL, signature: Release.Asset?) async throws
  {
    guard let signature, signature.name == asset.name + ".sig", signature.size == 64,
      let keyURL = Bundle.main.url(forResource: "UpdatePublicKey", withExtension: nil)
    else { throw Failure("Отсутствует подпись издателя обновления") }
    let sigURL = try await archive(signature)
    try verifyPublisher(
      archive: archiveURL, signature: Data(contentsOf: sigURL), key: Data(contentsOf: keyURL))
  }
  // The pending record, file replacement and any rollback belong to one transaction.
  private func beginUpdate(core: Bool = true) throws -> Int32? {
    guard !updating && !busy && proxy.isEmpty else {
      throw Failure("Сначала завершите активную операцию")
    }
    var lock: Int32?
    if core {
      let fd = open(dir.path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
      guard fd >= 0 else {
        if errno == EWOULDBLOCK {
          throw Failure(tr("Другая копия WarpScout уже изменяет ядро. Повторите позже."))
        }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
      }
      UserDefaults.standard.synchronize()
      lock = fd
    }
    updating = true
    return lock
  }

  private func endUpdate(_ lock: Int32?) {
    if let lock {
      UserDefaults.standard.synchronize()
      close(lock)
    }
    updating = false
  }

  private func activatePendingCore(
    _ candidate: PendingCore, compareInstalled: Bool = false, repair: CoreRepairOffer? = nil,
    defaults: UserDefaults = .standard
  ) async throws {
    try Task.checkCancellation()
    if compareInstalled, try await upToDateVersion(for: candidate.version) != nil {
      discard(candidate)
      return
    }
    let file = candidate.file(in: dir)
    do {
      guard candidate.matchesFile(in: dir) else {
        throw Failure(tr("Файл ожидающего ядра изменился. Проверьте обновления."))
      }
      guard try await coreVersion(file) == candidate.version else {
        throw Failure("Версия ядра не совпадает с релизом " + candidate.version)
      }
    } catch {
      if !(error is CoreLaunchIssue || error is CancellationError) { discard(candidate) }
      throw error
    }

    let before = try CoreFileStamp(managed)
    if let repair, before != repair.destination { throw ChangedCore() }
    var keepInstalled = false
    if before != nil {
      do {
        let version = try await coreVersion(managed)
        keepInstalled = !needsStableCoreUpdate(installed: version, stable: candidate.version)
      } catch {
        try Task.checkCancellation()
        if repair == nil { throw error }
      }
    }
    try Task.checkCancellation()
    guard pendingCore?.directory == candidate.directory else { throw CancellationError() }
    if !keepInstalled && !candidate.matchesFile(in: dir) {
      discard(candidate)
      throw Failure(tr("Файл ожидающего ядра изменился. Проверьте обновления."))
    }
    guard try CoreFileStamp(managed) == before else {
      throw ChangedCore()
    }
    if keepInstalled {
      if repair != nil { defaults.removeObject(forKey: "core") }
      discard(candidate)
      return
    }
    guard renamex_np(file.path, managed.path, before == nil ? UInt32(RENAME_EXCL) : 0) == 0 else {
      throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    defaults.removeObject(forKey: "core")
    discard(candidate)
  }

  func install(
    _ asset: Release.Asset, core: Bool, version: String, signature: Release.Asset? = nil,
    report: (String) -> Void = { _ in }
  ) async throws {
    let lock = try beginUpdate(core: core)
    defer { endUpdate(lock) }
    try await installLocked(
      asset, core: core, version: version, signature: signature, report: report)
  }

  private func installLocked(
    _ asset: Release.Asset, core: Bool, version: String, signature: Release.Asset? = nil,
    repair: CoreRepairOffer? = nil, report: (String) -> Void
  ) async throws {
    guard asset.browser_download_url.scheme == "https",
      asset.browser_download_url.host == "github.com"
    else { throw Failure("Некорректный адрес релиза") }
    let expected = version.hasPrefix("v") ? String(version.dropFirst()) : version
    if core, let candidate = pendingCore, candidate.version == expected,
      let digest = asset.digest, candidate.archiveDigest == digest, candidate.matchesFile(in: dir)
    {
      report("Проверяем версию ядра…")
      try await activatePendingCore(candidate, repair: repair)
      return
    }
    let id = UUID()
    let temp = dir.appendingPathComponent(id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    var recorded = false
    defer {
      if core {
        if !recorded {
          unlink(temp.appendingPathComponent("warpscout").path)
          rmdir(temp.path)
        }
      } else {
        try? FileManager.default.removeItem(at: temp)
      }
    }
    report("Проверяем архив…")
    let url = try await archive(asset, report: report)
    try Task.checkCancellation()
    if !core {
      try await checkPublisher(asset: asset, archiveURL: url, signature: signature)
    }
    report("Устанавливаем обновление…")
    let p = Process()
    p.currentDirectoryURL = temp
    if core {
      p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
      p.arguments = ["-xzf", url.path, "warpscout"]
    } else {
      p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
      p.arguments = ["-x", "-k", url.path, temp.path]
    }
    try p.run()
    await Task.detached { p.waitUntilExit() }.value
    guard p.terminationStatus == 0 else { throw Failure("Архив повреждён") }
    try Task.checkCancellation()
    if core {
      let file = temp.appendingPathComponent("warpscout")
      guard FileManager.default.isExecutableFile(atPath: file.path) else {
        throw Failure("Архив не содержит исполняемого ядра")
      }
      let candidate = PendingCore(
        directory: id, version: expected, digest: try PendingCore.checksum(file),
        archiveDigest: asset.digest)
      let previous = pendingCore
      // Old records only have a binary checksum. Compare the verified extraction once to keep their file.
      if var legacy = previous, legacy.archiveDigest == nil, legacy.version == expected,
        legacy.digest == candidate.digest, legacy.matchesFile(in: dir)
      {
        legacy.archiveDigest = asset.digest
        UserDefaults.standard.set(try JSONEncoder().encode(legacy), forKey: pendingKey)
        report("Проверяем версию ядра…")
        try await activatePendingCore(legacy, repair: repair)
        return
      }
      let previousData = UserDefaults.standard.data(forKey: pendingKey)
      UserDefaults.standard.set(try JSONEncoder().encode(candidate), forKey: pendingKey)
      recorded = true
      report("Проверяем версию ядра…")
      do {
        try await activatePendingCore(candidate, repair: repair)
      } catch {
        if error is CoreLaunchIssue {
          if let previous { discard(previous) }
        } else if pendingCore == nil || pendingCore?.directory == id {
          UserDefaults.standard.set(previousData, forKey: pendingKey)
          discard(candidate)
        }
        throw error
      }
      if let previous { discard(previous) }
    } else {
      let file = temp.appendingPathComponent("WarpScout.app")
      guard let bundle = Bundle(url: file), bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version
      else { throw Failure("Другая версия или идентификатор приложения") }
      guard bundle.executableArchitectures?.contains(Release.cpuType) == true else {
        throw Failure(tr("Архитектура обновления не подходит для этой сборки WarpScout."))
      }
      let verify = Process()
      verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
      verify.arguments = ["--verify", "--deep", "--strict", file.path]
      try verify.run()
      verify.waitUntilExit()
      guard verify.terminationStatus == 0 else { throw Failure("Ошибка проверки подписи") }
      let current = Bundle.main.bundleURL
      let backup = ".WarpScout-previous-" + UUID().uuidString + ".app"
      _ = try FileManager.default.replaceItemAt(
        current, withItemAt: file, backupItemName: backup, options: .withoutDeletingBackupItem)
      let old = current.deletingLastPathComponent().appendingPathComponent(backup)
      let conf = NSWorkspace.OpenConfiguration()
      conf.createsNewApplicationInstance = true
      if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
        conf.environment = ["CFFIXED_USER_HOME": home]
      }
      do {
        _ = try await NSWorkspace.shared.openApplication(at: current, configuration: conf)
      } catch {
        _ = try FileManager.default.replaceItemAt(current, withItemAt: old)
        throw error
      }
      try? FileManager.default.removeItem(at: old)
      NSApp.terminate(nil)
    }
  }
}

func verifyPublisher(archive: URL, signature: Data, key: Data) throws {
  let publisher = try Curve25519.Signing.PublicKey(rawRepresentation: key)
  guard
    publisher.isValidSignature(
      signature, for: try Data(contentsOf: archive, options: .mappedIfSafe))
  else {
    throw Failure("Подпись издателя обновления недействительна")
  }
}

enum CoreLaunchIssue: LocalizedError, Equatable {
  case permissionDenied
  case signal(Int32)

  var errorDescription: String? {
    switch self {
    case .permissionDenied: return tr("macOS отказала в запуске ядра.")
    case .signal(let number): return tr("Ядро завершено сигналом") + " " + String(number) + "."
    }
  }
}

func coreVersion(_ file: URL) async throws -> String {
  try Task.checkCancellation()
  let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
    throw POSIXError(.EIO)
  }
  defer { try? FileManager.default.removeItem(at: output) }
  let handle = try FileHandle(forWritingTo: output)
  defer { try? handle.close() }
  let process = Process()
  process.executableURL = file
  process.arguments = ["version"]
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = handle
  process.standardError = FileHandle.nullDevice
  do {
    try process.run()
  } catch let error as NSError {
    let cause = (error.userInfo[NSUnderlyingErrorKey] as? NSError) ?? error
    if (cause.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(cause.code))
      || (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError)
    {
      throw CoreLaunchIssue.permissionDenied
    }
    throw error
  }
  defer {
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
    }
  }
  let deadline = ContinuousClock.now + .seconds(5)
  while process.isRunning {
    guard ContinuousClock.now < deadline else {
      throw Failure(tr("Ядро не ответило на команду version."))
    }
    try await Task.sleep(for: .milliseconds(40))
  }
  let outputSize = try handle.offset()
  if process.terminationReason == .uncaughtSignal {
    throw CoreLaunchIssue.signal(process.terminationStatus)
  }
  guard process.terminationStatus == 0, outputSize < 256 else {
    throw Failure(tr("Ядро не смогло сообщить версию."))
  }
  let actual = try String(contentsOf: output, encoding: .utf8).trimmingCharacters(
    in: .whitespacesAndNewlines)
  guard
    actual == "dev" || actual == "(devel)"
      || actual.range(
        of: #"^v?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"#,
        options: .regularExpression) != nil
  else { throw Failure(tr("Ядро вернуло некорректную версию.")) }
  return actual.hasPrefix("v") ? String(actual.dropFirst()) : actual
}
