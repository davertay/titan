import ClientProtocol
import os

/// Why a copy was wiped, to be filled again from the beginning of the daemon's log.
enum RebuildReason: Hashable, Sendable, CustomStringConvertible {
  case differentTables
  case differentLog(copy: String, daemon: String)
  case pastEndOfLog(LogPosition)

  var description: String {
    switch self {
    case .differentTables:
      "its tables aren't the ones this version of Titan uses"
    case .differentLog(let copy, let daemon):
      "it followed log \(copy), but the daemon's log is \(daemon)"
    case .pastEndOfLog(let position):
      "it ended at event \(position.sequence), past the end of the daemon's log"
    }
  }

  func log() {
    Logger(subsystem: "com.handinclaw.titan", category: "DaemonSync")
      .notice("Wiped the copy of the daemon's data to rebuild it: \(description, privacy: .public)")
  }
}
