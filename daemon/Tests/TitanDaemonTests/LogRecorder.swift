import Logging
import Synchronization

/// Collects every log line, at every level, with its metadata.
final class LogRecorder: Sendable {
  private let lines = Mutex<[String]>([])

  var text: String { lines.withLock { $0.joined(separator: "\n") } }

  /// The lines at `warning` or above.
  var warnings: [String] { lines.withLock { $0.filter { ["warning ", "error ", "critical "].contains(where: $0.hasPrefix) } } }

  var logger: Logger {
    Logger(label: "test") { _ in Handler(recorder: self) }
  }

  /// Runs until the suite's time limit if the text never appears in that many lines.
  func waitFor(_ text: String, lines count: Int = 1) async throws {
    while lines.withLock({ $0.count { $0.contains(text) } }) < count {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private struct Handler: LogHandler {
    let recorder: LogRecorder
    var metadata: Logger.Metadata = [:]
    var logLevel = Logger.Level.trace

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
      get { metadata[key] }
      set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
      let metadata = metadata.merging(event.metadata ?? [:]) { _, new in new }
      recorder.lines.withLock { $0.append("\(event.level) \(event.message) \(metadata)") }
    }
  }
}
