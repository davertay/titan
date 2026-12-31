import IssueReporting
import Logging

/// Logs diagnostics to `Logger.current`, so that one reported within a session carries the session ID.
struct LogIssueReporter: IssueReporter {
  func reportIssue(
    _ message: @autoclosure () -> String?,
    severity: IssueSeverity,
    fileID: StaticString,
    filePath: StaticString,
    line: UInt,
    column: UInt
  ) {
    let level: Logger.Level =
      switch severity {
      case .warning: .warning
      case .error: .error
      }
    Logger.current.log(level: level, "\(message() ?? "Issue reported")", metadata: ["location": "\(fileID):\(line)"])
  }
}
