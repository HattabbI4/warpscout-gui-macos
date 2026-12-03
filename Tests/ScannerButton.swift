import SwiftUI

// In the test build SwiftUI activates the same button action that handles a user's click.
struct ScannerButtonProbe: PrimitiveButtonStyle {
  let ready: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.task(id: ready) {
      guard ready else { return }
      configuration.trigger()
      let log = Engine.shared.dir.appendingPathComponent("scan-args")
      do {
        while !FileManager.default.fileExists(atPath: log.path) {
          try await Task.sleep(for: .milliseconds(20))
        }
        let args = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(
          String.init)
        let expected = ProcessInfo.processInfo.environment["EXPECTED_TRAILERS"]!
        guard ScanArguments(args)["proto"] == "awg31",
          args.filter({ $0.contains("random-trailers") }) == ["-random-trailers=" + expected]
        else {
          print(
            "FAIL scanner button expected trailers=" + expected + ", got "
              + String(describing: args))
          exit(1)
        }
        print("PASS scanner button sent -random-trailers=" + expected)
        exit(0)
      } catch is CancellationError {
        return
      } catch { fatalError(error.localizedDescription) }
    }
  }
}
