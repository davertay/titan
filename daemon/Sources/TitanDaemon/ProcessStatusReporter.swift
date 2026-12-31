import ClientProtocol
import Dependencies
import Foundation

/// Reports on this process and its connections. Uptime counts from when the reporter was created.
struct ProcessStatusReporter: StatusReporting {
  private let version: String
  private let connections: any ConnectionCounting
  private let uptime: @Sendable () -> Duration

  init(version: String, connections: any ConnectionCounting) {
    @Dependency(\.continuousClock)
    var clock
    self.version = version
    self.connections = connections
    self.uptime = Self.stopwatch(clock)
  }

  func status() -> DaemonStatus {
    DaemonStatus(
      version: version,
      pid: Int(ProcessInfo.processInfo.processIdentifier),
      uptime: Int(uptime().components.seconds),
      clients: connections.count(of: .client),
      hosts: connections.count(of: .host)
    )
  }

  private static func stopwatch(_ clock: some Clock<Duration>) -> @Sendable () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }
}
