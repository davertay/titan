import IssueReporting
import Logging

public enum DaemonLog {
  /// Sends logs and diagnostics to stderr and, on macOS, to the unified log.
  /// Call this only once, before anything reads `Logger.current`.
  public static func bootstrap() {
    LoggingSystem.bootstrap { label in
      let stderr = StreamLogHandler.standardError(label: label)
      #if canImport(os)
        return MultiplexLogHandler([stderr, UnifiedLogHandler(label: label)])
      #else
        return stderr
      #endif
    }
    #if DEBUG
      IssueReporters.current = [.default, LogIssueReporter()]
    #else
      IssueReporters.current = [LogIssueReporter()]
    #endif
  }
}
