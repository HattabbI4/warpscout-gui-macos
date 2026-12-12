import Foundation

// Compile with Sources/Core.swift. The test executable also supplies the offline core.
@main struct ScanActions {
  static func fixture(_ command: String) {
    FileManager.default.createFile(atPath: "fixture-called", contents: nil)
    if command == "scan" {
      if CommandLine.arguments.last == "-h" {
        let legacy = FileManager.default.fileExists(atPath: "legacy-core")
        print("  -padding RANGE       bytes per packet" + (legacy ? "" : " (default 16-128)"))
        print("  -random-trailers     random trailers" + (legacy ? "" : " (default true)"))
        return
      }
      if !CommandLine.arguments.contains("-exclude-node")
        && (CommandLine.arguments.contains("-gen-junk") || CommandLine.arguments.contains("fail"))
      {
        let options = ScanArguments(Array(CommandLine.arguments.dropFirst(2)))
        let output = URL(fileURLWithPath: options["conf"]!)
        if output.lastPathComponent == "fail" {  // A valid done event followed by a failed -conf write.
          print(
            #"{"event":"done","result":{"working":[{"endpoint":"192.0.2.9:2408"}],"proto":"awg31","best":"192.0.2.9:2408"}}"#
          )
          print("config export failed")
          fflush(stdout)
          exit(1)
        }
        try!
          "[Interface]\nPrivateKey = TEST-PRIVATE\nJc = 77\nJmin = 8\nJmax = 56\n[Peer]\nPublicKey = TEST-PUBLIC\nEndpoint = 192.0.2.3:2408\n"
          .write(to: output, atomically: true, encoding: .utf8)
        print(
          #"{"event":"done","result":{"working":[{"endpoint":"192.0.2.3:2408"}],"proto":"awg","best":"192.0.2.3:2408"}}"#
        )
        return
      }
      for (suffix, loss, delay, node, country) in [
        (1, 25, 10, "DME", "RU"), (2, 0, 40, "ARN", "SE"), (3, 0, 20, "HEL", "FI"),
      ] {
        print(
          #"{"event":"endpoint","endpoint":{"endpoint":"192.0.2.\#(suffix):2408","node":"\#(node)","node_country":"\#(country)","loss_pct":\#(loss),"ping_ms":\#(delay)}}"#
        )
      }
      if CommandLine.arguments.contains("speed") {
        print(#"{"event":"progress","phase":"speed","done":1,"total":3}"#)
        if FileManager.default.fileExists(atPath: "finish-speed") {
          print(
            #"{"event":"done","result":{"working":[{"endpoint":"192.0.2.2:2408","speed_mbps":10}],"proto":"wg","best":"192.0.2.2:2408"}}"#
          )
          return
        }
      }
    } else {
      try! JSONEncoder().encode(Array(CommandLine.arguments.dropFirst(2))).write(
        to: URL(fileURLWithPath: "proxy-args"), options: .atomic)
      print("SOCKS5 socks5h://127.0.0.1:1080")
    }
    fflush(stdout)
    Thread.sleep(forTimeInterval: 15)
  }

  @MainActor static func until(_ predicate: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(5)
    while !predicate() {
      guard ContinuousClock.now < end else {
        throw Failure("Timed out waiting for the core action")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @MainActor static func checkPathConflicts(in directory: URL) async throws {
    let engine = Engine(dir: directory, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
    let results = directory.appendingPathComponent("scan.json")
    let calls = directory.appendingPathComponent("fixture-called")
    let fm = FileManager.default
    func reject(_ arguments: [String]) async {
      engine.error = ""
      await engine.start(arguments)
      precondition(
        engine.error.contains(tr("Конфликт путей. Выберите другой файл:")),
        "Expected a path conflict for " + arguments.joined(separator: " "))
      precondition(!fm.fileExists(atPath: calls.path), "Core launched before path validation")
    }
    // First launch: neither the account nor the result file exists yet.
    await reject(["-a", "scan.json"])
    await reject(["--account=" + results.path])
    await reject(["-conf", "./scan.json"])
    await reject(["-o", "account.json"])
    await reject(["-a", "new.json", "-conf", "./new.json"])
    await reject(["-conf", "output.json", "--output=output.json"])
    if try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
      .volumeSupportsCaseSensitiveNames == false
    {
      await reject(["-a", "SCAN.JSON"])
    }
    let alias = directory.appendingPathComponent("alias")
    try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "scan.json")
    await reject(["-a", "alias"])
    precondition(
      !fm.fileExists(atPath: results.path) && !fm.fileExists(atPath: engine.account.path))
    let keys = Data("test account keys".utf8)
    let previous = Data("previous scan".utf8)
    try keys.write(to: engine.account)
    try previous.write(to: results)
    let hardLink = directory.appendingPathComponent("linked-account")
    try fm.linkItem(at: engine.account, to: hardLink)
    await reject(["-a", "other-account", "-conf", "linked-account"])
    await reject(["-o", "alias"])
    do {
      try engine.writeConfig(Data(), to: engine.account)
      preconditionFailure("Export replaced account")
    } catch {}
    let after = try Data(contentsOf: engine.account)
    let resultAfter = try Data(contentsOf: results)
    precondition(keys == after && previous == resultAfter)
    print("PASS path conflicts before registration or scan; account and last scan preserved")
  }
  @MainActor static func checkAWG31Settings(in directory: URL) async throws {
    let binary = URL(fileURLWithPath: CommandLine.arguments[0])
    let engine = Engine(dir: directory, executable: binary)
    try Data(#"{"private_key":"TEST","peer_public_key":"TEST"}"#.utf8).write(to: engine.account)

    func checkProxy(_ engine: Engine, padding: String, trailers: Bool) async throws {
      let proxy = Task { await engine.connect(engine.scan.rows[0]) }
      try await until { engine.ready }
      let data = try Data(contentsOf: directory.appendingPathComponent("proxy-args"))
      let args = try JSONDecoder().decode([String].self, from: data)
      precondition(zip(args, args.dropFirst()).contains { $0 == "-padding" && $1 == padding })
      precondition(args.contains("-random-trailers=\(trailers)"))
      engine.stopProxy()
      await proxy.value
    }

    for (extra, padding, trailers) in [
      ([String](), "16-128", true), (["-random-trailers=false"], "16-128", false),
      (["-padding", "0", "-random-trailers=false"], "0", false),
      (["-padding", "5-9", "-random-trailers"], "5-9", true),
    ] {
      let task = Task { await engine.start(["-p", "awg31"] + extra) }
      try await until { engine.scan.rows.count == 3 }
      engine.stop()
      await task.value
      let saved = Engine(dir: directory, executable: binary)
      precondition(saved.scan.nativeProfile == nil && saved.scan.date != nil)
      let conf = String(decoding: try saved.config(saved.scan.rows[0]), as: UTF8.self)
      precondition(conf.contains("ContentPaddingAddition = " + padding))
      precondition(conf.contains("RandomTrailers = on") == trailers)
      try await checkProxy(saved, padding: padding, trailers: trailers)
      engine.scan = Scan()
    }

    try Data().write(to: directory.appendingPathComponent("legacy-core"))
    let scan = Task { await engine.start(["-p", "awg31"]) }
    try await until { engine.scan.rows.count == 3 }
    engine.stop()
    await scan.value
    let legacy = Engine(dir: directory, executable: binary)
    let conf = String(decoding: try legacy.config(legacy.scan.rows[0]), as: UTF8.self)
    precondition(conf.contains("ContentPaddingAddition = 0") && !conf.contains("RandomTrailers"))
    try await checkProxy(legacy, padding: "0", trailers: false)
    // Older GUIs could save this same partial result with either core 0.17 or 0.18.
    legacy.scan.options = ["-p", "awg31"]
    let argsFile = directory.appendingPathComponent("proxy-args")
    try FileManager.default.removeItem(at: argsFile)
    await legacy.connect(legacy.scan.rows[0])
    let rescan = tr("В результате не сохранены параметры AmneziaWG 3.1. Повторите сканирование.")
    precondition(legacy.error == rescan && !FileManager.default.fileExists(atPath: argsFile.path))
    do {
      _ = try legacy.config(legacy.scan.rows[0])
      preconditionFailure("Exported guessed AWG 3.1 settings")
    } catch { precondition(error.localizedDescription == rescan) }
    legacy.scan.nativeProfile =
      "[Interface]\nContentPaddingAddition = 16-128\nRandomTrailers = on\n[Peer]\nEndpoint = 192.0.2.3:2408\n"
    try await checkProxy(legacy, padding: "16-128", trailers: true)
    print("PASS AWG 3.1 scan defaults, explicit overrides, partial export and saved SOCKS settings")
  }

  @MainActor static func checkClientExport(in directory: URL) throws {
    let e = Engine(dir: directory)
    e.scan.account = e.account.path
    try Data(
      #"{"private_key":"priv","peer_public_key":"pub","outer":{"private_key":"outer","peer_public_key":"outer-pub"},"masque":{"id":"id","token":"token","private_key":"mpriv","peer_public_key":"mpub","ipv4":"10.0.0.1","ipv6":"::1"}}"#
        .utf8
    ).write(to: e.account)
    func row(_ address: String, _ tun: Double, _ ping: Double, _ speed: Double) -> Endpoint {
      Endpoint(
        endpoint: address, node: nil, node_city: nil, node_country: nil, seen_as: nil,
        tun_ping_ms: tun, ping_ms: ping, loss_pct: 0, speed_mbps: speed, torn: false)
    }
    let ep = row("[2001:db8::1]:500", 10.91, 2, 1)
    let other = row("192.0.2.2:500", 10.12, 3, 5)
    precondition(ep.ranksBefore(other))
    precondition(row("b", 0.201, 2, 1).ranksBefore(row("a", 0.204, 3, 1)))
    func entries(_ format: String) throws -> [[String: Any]] {
      try JSONSerialization.jsonObject(with: e.clientConfig(ep, format: format)) as! [[String: Any]]
    }
    e.scan.proto = "wg"
    let wg = try entries("sing-box")[0]
    let peer = (wg["peers"] as! [[String: Any]])[0]
    precondition(peer["address"] as? String == "2001:db8::1" && peer["port"] as? Int == 500)
    let xwg = try entries("xray")[0]["settings"] as! [String: Any]
    precondition(xwg["remoteDNS"] as? [String] == ["1.1.1.1", "1.0.0.1"])
    e.scan.options = ["-dns", "9.9.9.9, ,", "-mtu", "0x578"]
    let custom = try entries("xray")[0]["settings"] as! [String: Any]
    precondition(custom["remoteDNS"] as? [String] == ["9.9.9.9"] && custom["mtu"] as? Int == 1400)
    for (input, expected) in [
      ("+0X_578", 1400), ("0b101_0", 10), ("0o10", 8), ("-010", -8), ("00", 0),
    ] {
      let value = try ScanArguments(["-mtu", input]).integer("mtu")
      precondition(value == expected)
    }
    for input in ["0x", "09", "1__0", "0b2", "1_"] {
      precondition((try? ScanArguments(["-mtu", input]).integer("mtu")) == nil)
    }
    precondition(e.clientFormats == ["xray"])
    e.scan.options = ["-through", "192.0.2.3"]
    let profile =
      "[Interface]\nAddress = 10.0.0.1/32\nPrivateKey = {private}\n[Peer]\nPublicKey = {public}\nEndpoint = 192.0.2.3:2408\nAllowedIPs = 0.0.0.0/0\nPersistentKeepalive = 25\n"
    e.scan.nativeProfile = profile + profile
    let chain = try entries("sing-box")
    precondition(chain.count == 2 && chain[1]["detour"] as? String == chain[0]["tag"] as? String)
    precondition(
      chain[0]["private_key"] as? String == "outer" && chain[1]["private_key"] as? String == "priv")
    let xchain = try entries("xray")
    for (index, host, port, endpoint) in [
      (0, "192.0.2.3", 2408, "192.0.2.3:2408"), (1, "2001:db8::1", 500, ep.id),
    ] {
      let peer = (chain[index]["peers"] as! [[String: Any]])[0]
      precondition(peer["address"] as? String == host && peer["port"] as? Int == port)
      let settings = xchain[index]["settings"] as! [String: Any]
      let xpeer = (settings["peers"] as! [[String: Any]])[0]
      precondition(xpeer["endpoint"] as? String == endpoint)
    }
    let stream = xchain[1]["streamSettings"] as! [String: [String: String]]
    precondition(stream["sockopt"]?["dialerProxy"] == xchain[0]["tag"] as? String)
    e.scan.options += ["-inner-proto", "awg"]
    precondition(e.clientFormats.isEmpty)
    e.scan.nativeProfile = nil
    e.scan.proto = "awg31"
    e.scan.options = ["-padding", "16-128", "-random-trailers=true", "-jc", "010"]
    let awg = try entries("xray")[0]["settings"] as! [String: Any]
    precondition(
      awg["randomTrailers"] as? Bool == true && awg["contentPaddingAddition"] as? String == "16-128"
    )
    precondition(awg["jc"] as? Int == 8)
    precondition(e.clientFormats == ["xray"])
    for proto in ["masque", "masque-h2"] {
      e.scan.proto = proto
      e.scan.options = ["-masque-sni", "test.example", "-6", "-dns", "9.9.9.9, ,"]
      let masque = try entries("xray")[0]
      precondition((masque["settings"] as! [String: Any])["remoteDNS"] as? [String] == ["9.9.9.9"])
      let tls = (masque["streamSettings"] as! [String: Any])["tlsSettings"] as! [String: Any]
      precondition(
        tls["serverName"] as? String == "test.example"
          && tls["alpn"] as? [String] == [proto == "masque" ? "h3" : "h2"])
    }
    e.scan.options = ["-table-off"]
    precondition(e.clientFormats.isEmpty)
    print("PASS offline selected-server exports and v0.19 ordering")
  }

  @MainActor static func main() async throws {
    if let command = CommandLine.arguments.dropFirst().first {
      fixture(command)
      return
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let engine = Engine(dir: directory, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
    try checkClientExport(in: directory.appendingPathComponent("export"))
    try await checkAWG31Settings(in: directory.appendingPathComponent("awg31"))
    try await checkPathConflicts(
      in: directory.appendingPathComponent("collisions", isDirectory: true))
    try Data("{}".utf8).write(to: engine.account)
    let speed = Task { await engine.start(["-best-by", "speed"]) }
    try await until { engine.phase.contains("1/3") }
    precondition(engine.scan.rows.count == 3 && engine.scan.best == nil)
    engine.stop()
    await speed.value
    let stopped = Engine(dir: directory).scan
    precondition(stopped.rows.count == 3 && stopped.best == nil)
    try Data().write(to: directory.appendingPathComponent("finish-speed"))
    await engine.start(["-best-by", "speed"])
    precondition(engine.scan.best == "192.0.2.2:2408")
    let scan = Task { await engine.start(["-p", "awg"]) }
    try await until { engine.scan.rows.count == 3 }
    let order = [3, 2, 1].map { "192.0.2.\($0):2408" }
    precondition(engine.scan.rows.map(\.id) == order && engine.scan.best == order[0])
    engine.stop()
    await scan.value
    let restored = Engine(dir: directory)
    precondition(restored.scan.rows.map(\.id) == order)
    let first = engine.scan.rows[0]
    let second = engine.scan.rows[1]
    let proxy = Task { await engine.connect(first) }
    try await until { engine.ready }
    await engine.connect(second)
    try await until { engine.ready && engine.proxy == second.id }
    engine.scan.proto = "wg"
    engine.scan.options = ["-p", "wg"]
    precondition(!engine.isActiveProxy(second))
    await engine.connect(second)
    try await until { engine.ready && engine.isActiveProxy(second) }
    engine.scan.account = directory.appendingPathComponent("another-account").path
    precondition(!engine.isActiveProxy(second))
    await engine.connect(second)
    try await until { engine.ready && engine.isActiveProxy(second) }
    await engine.connect(second)
    await proxy.value
    precondition(engine.proxy.isEmpty && !engine.ready && engine.error.isEmpty)
    let argsFile = directory.appendingPathComponent("proxy-args")
    let filtered = Task {
      await engine.start([
        "-p", "awg", "-gen-junk", "-node", "dme, ARN, HEL", "-country", "RU,se,FI", "-exclude-node",
        "dMe", "-exclude-country", "FI",
      ])
    }
    try await until { engine.scan.rows.first?.node == "ARN" && engine.scan.rows.count == 1 }
    engine.stop()
    await filtered.value
    let partial = Engine(dir: directory, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
    precondition(
      partial.scan.rows.map(\.node) == ["ARN"] && partial.scan.best == partial.scan.rows.first?.id)
    try FileManager.default.removeItem(at: argsFile)
    await partial.connect(partial.scan.rows[0])
    precondition(
      partial.error.contains("профиль AWG")
        && !FileManager.default.fileExists(atPath: argsFile.path))
    let unknown = try JSONDecoder().decode(
      Endpoint.self, from: Data(#"{"endpoint":"192.0.2.8:500"}"#.utf8))
    for key in ["node", "country"] {
      precondition(!ScanArguments(["-" + key, "DME"]).endpointFilter()(unknown))
      precondition(ScanArguments(["-exclude-" + key, "DME"]).endpointFilter()(unknown))
      precondition(!ScanArguments(["-" + key, "NO"]).endpointFilter()(partial.scan.rows[0]))
    }
    for outer in [nil, "awg"] as [String?] {
      engine.scan.proto = "awg31"
      engine.scan.options =
        [
          "-through", "192.0.2.4:2408", "-inner-proto", "awg31", "-padding=0",
          "-random-trailers=false",
        ] + (outer.map { ["-p", $0] } ?? [])
      let nested = Task { await engine.connect(first) }
      try await until { engine.ready }
      let argv = try JSONDecoder().decode([String].self, from: Data(contentsOf: argsFile))
      let pairs = zip(argv, argv.dropFirst())
      precondition(pairs.contains { $0 == "-p" && $1 == (outer ?? "wg") })
      precondition(pairs.contains { $0 == "-inner-proto" && $1 == "awg31" })
      engine.stopProxy()
      await nested.value
    }
    print(
      "PASS live node/country filters, cancelled scan restore, missing AWG profile and nested SOCKS protocols"
    )
    let account = directory.appendingPathComponent("json")
    try Data(
      #"{"ipv4":"172.16.0.2","ipv6":"2001:db8::1","private_key":"TEST-PRIVATE","peer_public_key":"TEST-PUBLIC"}"#
        .utf8
    ).write(to: account)
    let command = [
      "-a", "json", "-p", "awg31", "-6", "-no-dns", "-jc", "9", "-random-trailers",
      "-random-trailers=false", "-conf", "fail", "--json=true",
    ]
    precondition(ScanArguments(command).forwarded == Array(command.dropLast()))
    precondition(
      ScanArguments(["-a", "--json", "-stream-json=false"]).forwarded == ["-a", "--json"])
    await engine.start(command)
    precondition(
      engine.scan.account == account.path && engine.error.contains("config export failed"))
    let afterError = Engine(dir: directory)
    precondition(afterError.scan.best == "192.0.2.9:2408" && afterError.scan.rows.count == 1)
    let text = String(decoding: try afterError.config(afterError.scan.rows[0]), as: UTF8.self)
    precondition(text.contains("Address = 2001:db8::1/128") && text.contains("AllowedIPs = ::/0"))
    precondition(
      text.contains("Jc = 9") && !text.contains("DNS =") && !text.contains("RandomTrailers"))
    engine.scan.options += [
      "--no-dns=false", "-dns", "9.9.9.9", "-mtu=1320", "-table-off", "-i1", "none",
      "-random-trailers=true",
    ]
    let toggled = String(decoding: try engine.config(second), as: UTF8.self)
    for line in ["DNS = 9.9.9.9", "MTU = 1320", "Table = off", "RandomTrailers = on"] {
      precondition(toggled.contains(line))
    }
    precondition(!toggled.contains("I1 ="))
    await engine.start(["-a", "json", "-p", "awg", "-gen-junk"])
    let resolved = Task { await engine.connect(second) }
    try await until { engine.ready }
    let argv = try JSONDecoder().decode([String].self, from: Data(contentsOf: argsFile))
    precondition(!argv.contains("-gen-junk"))
    for (flag, value) in [("-jc", "77"), ("-jmin", "8"), ("-jmax", "56")] {
      precondition(zip(argv, argv.dropFirst()).contains { $0 == flag && $1 == value })
    }
    engine.stopProxy()
    await resolved.value
    let persisted = Engine(dir: directory)
    let generated = String(decoding: try persisted.config(second), as: UTF8.self)
    precondition(
      generated.contains("Jc = 77") && generated.contains("Endpoint = " + second.id)
        && generated.contains("PrivateKey = TEST-PRIVATE"))
    let saved = try String(
      contentsOf: directory.appendingPathComponent("scan.json"), encoding: .utf8)
    precondition(!saved.contains("TEST-PRIVATE"))
    let savedURL = directory.appendingPathComponent("scan.json")
    try FileManager.default.removeItem(at: savedURL)
    try FileManager.default.createDirectory(at: savedURL, withIntermediateDirectories: true)
    await engine.start(command)
    precondition(
      engine.scan.rows.count == 1 && engine.error.contains("только в этом сеансе")
        && engine.error.contains("config export failed"))
    print(
      "PASS config options, argument values, generated profile, done + failure and persistence error"
    )
    print("PASS live ranking, cancellation, restored results, SOCKS5 switch and stop")
  }
}
