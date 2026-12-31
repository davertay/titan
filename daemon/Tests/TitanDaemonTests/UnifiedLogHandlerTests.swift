#if canImport(os)
  import Foundation
  import Logging
  import OSLog
  import Testing

  @testable import TitanDaemon

  @Suite(.timeLimit(.minutes(1)))
  struct UnifiedLogHandlerTests {
    /// Unique, so that the test finds only its own entries.
    private let label = UUID().uuidString

    @Test
    func writesReadableTextWithMetadata() throws {
      var logger = logger
      logger[metadataKey: "session"] = "s1"
      logger.info("Launched \(label)", metadata: ["pid": "42"])
      logger.warning("Failed", error: CocoaError(.fileNoSuchFile), metadata: ["session": "s2"])
      let texts = try entries().map(\.composedMessage)
      try #require(texts.count == 2)
      #expect(texts[0] == "pid=42 session=s1 Launched \(label)")
      #expect(texts[1].hasPrefix("error="))
      #expect(texts[1].hasSuffix("session=s2 Failed"))
    }

    @Test
    func savesInfoAtDefaultLevel() throws {
      var logger = logger
      logger.logLevel = .trace
      for level in Logging.Logger.Level.allCases { logger.log(level: level, "\(level)") }
      let levels = Dictionary(uniqueKeysWithValues: try entries().map { ($0.composedMessage, $0.level) })
      #expect(levels["info"] == .notice)
      #expect(levels["notice"] == .notice)
      #expect(levels["warning"] == .error)
      #expect(levels["error"] == .error)
      #expect(levels["critical"] == .fault)
    }

    private var logger: Logging.Logger {
      Logging.Logger(label: label) { UnifiedLogHandler(label: $0) }
    }

    private func entries() throws -> [OSLogEntryLog] {
      let filter = NSPredicate(format: "subsystem == %@ AND category == %@", "com.handinclaw.titan.daemon", label)
      return try OSLogStore(scope: .currentProcessIdentifier).getEntries(matching: filter).compactMap { $0 as? OSLogEntryLog }
    }
  }
#endif
