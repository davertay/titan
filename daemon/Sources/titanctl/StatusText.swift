import ClientProtocol
import Foundation

struct StatusText: CustomStringConvertible {
  let description: String

  init(_ status: DaemonStatus) {
    let uptime = Duration.seconds(status.uptime)
      .formatted(
        .units(allowed: [.days, .hours, .minutes, .seconds], width: .narrow).locale(Locale(identifier: "en_US_POSIX"))
      )
    description = """
      Titan daemon is running
        Version   \(status.version)
        PID       \(status.pid)
        Uptime    \(uptime)
        Clients   \(status.clients)
        Hosts     \(status.hosts)
      """
  }
}
