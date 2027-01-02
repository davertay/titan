#if canImport(os)
  import Logging
  import os

  /// Writes to Apple's unified log. Everything is public there, so it must never be given a token or prompt text.
  struct UnifiedLogHandler: LogHandler {
    static let subsystem = "com.handinclaw.titan.daemon"

    var metadata: Logging.Logger.Metadata = [:]
    var logLevel = Logging.Logger.Level.info
    private let write: @Sendable (OSLogType, String) -> Void

    init(label: String) {
      let log = os.Logger(subsystem: Self.subsystem, category: label)
      self.init { type, text in log.log(level: type, "\(text, privacy: .public)") }
    }

    init(write: @escaping @Sendable (OSLogType, String) -> Void) {
      self.write = write
    }

    subscript(metadataKey key: String) -> Logging.Logger.Metadata.Value? {
      get { metadata[key] }
      set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
      write(Self.type(for: event.level), text(for: event))
    }

    private func text(for event: LogEvent) -> String {
      var metadata = metadata.merging(event.metadata ?? [:]) { _, new in new }
      if let error = event.error { metadata["error"] = "\(error)" }
      // Metadata comes first because the unified log cuts off long text.
      return (metadata.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } + ["\(event.message)"]).joined(separator: " ")
    }

    /// Apple's `info` level isn't saved to disk.
    private static func type(for level: Logging.Logger.Level) -> OSLogType {
      switch level {
      case .trace, .debug: .debug
      case .info, .notice: .default
      case .warning, .error: .error
      case .critical: .fault
      }
    }
  }
#endif
