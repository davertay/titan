import IssueReporting
import Logging
import Testing

@testable import TitanDaemon

struct LogIssueReporterTests {
  @Test(arguments: [(IssueSeverity.warning, "warning"), (.error, "error")])
  func logsSeverityLocationAndSessionID(severity: IssueSeverity, level: String) throws {
    let log = LogRecorder()
    let session = HostSession(id: "s1", store: TestHostMessageStore(), clock: ContinuousClock(), uuid: .incrementing, logger: log.logger) {}
    let line: UInt = #line + 3
    withLogger(session.logger) { _ in
      withIssueReporters([LogIssueReporter()]) {
        reportIssue("Out of ink", severity: severity)
      }
    }
    let entry = try #require(log.text.split(separator: "\n").first)
    #expect(entry.hasPrefix("\(level) Out of ink "))
    #expect(entry.contains(#""location": TitanDaemonTests/LogIssueReporterTests.swift:\#(line)"#))
    #expect(entry.contains(#""session": s1"#))
  }
}
