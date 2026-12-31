import ClientProtocol
import Dependencies
import Foundation

/// Reports on this process. Uptime counts from when the reporter was created.
struct ProcessStatusReporter: StatusReporting {
  private let version: String
  private let uptime: @Sendable () -> Duration

  init(version: String) {
    @Dependency(\.continuousClock)
    var clock
    self.version = version
    self.uptime = Self.stopwatch(clock)
  }

  func status() -> DaemonStatus {
    DaemonStatus(
      version: version,
      pid: Int(ProcessInfo.processInfo.processIdentifier),
      uptime: Int(uptime().components.seconds)
    )
  }

  private static func stopwatch(_ clock: some Clock<Duration>) -> @Sendable () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }
}
