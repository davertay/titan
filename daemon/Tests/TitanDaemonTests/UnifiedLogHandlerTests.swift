#if canImport(os)
  import Foundation
  import Logging
  import OSLog
  import Synchronization
  import Testing

  @testable import TitanDaemon

  @Suite(.timeLimit(.minutes(1)))
  final class UnifiedLogHandlerTests: Sendable {
    private let entries = Mutex<[(text: String, type: OSLogType)]>([])

    @Test
    func writesReadableTextWithMetadata() throws {
      var logger = logger
      logger[metadataKey: "session"] = "s1"
      logger.info("Launched", metadata: ["pid": "42"])
      logger.warning("Failed", error: CocoaError(.fileNoSuchFile), metadata: ["session": "s2"])
      let texts = entries.withLock { $0.map(\.text) }
      try #require(texts.count == 2)
      #expect(texts[0] == "pid=42 session=s1 Launched")
      #expect(texts[1].hasPrefix("error="))
      #expect(texts[1].hasSuffix("session=s2 Failed"))
    }

    @Test
    func savesInfoAtDefaultLevel() {
      var logger = logger
      logger.logLevel = .trace
      for level in Logging.Logger.Level.allCases { logger.log(level: level, "\(level)") }
      let levels = entries.withLock { Dictionary(uniqueKeysWithValues: $0.map { ($0.text, $0.type) }) }
      #expect(levels["trace"] == .debug)
      #expect(levels["debug"] == .debug)
      #expect(levels["info"] == .default)
      #expect(levels["notice"] == .default)
      #expect(levels["warning"] == .error)
      #expect(levels["error"] == .error)
      #expect(levels["critical"] == .fault)
    }

    @Test
    func dropsDebugBelowDefaultLogLevel() {
      logger.debug("Not emitted")
      #expect(entries.withLock { $0.isEmpty })
    }

    private var logger: Logging.Logger {
      Logging.Logger(label: "test") { _ in
        UnifiedLogHandler { type, text in
          self.entries.withLock { $0.append((text, type)) }
        }
      }
    }
  }
#endif
