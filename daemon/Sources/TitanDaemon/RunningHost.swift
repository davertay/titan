/// A host that was launched, from then until it is gone.
protocol RunningHost: Sendable {
  /// Returns at once if the host is already gone.
  func waitUntilExit() async -> HostExit

  /// Asks the host to exit, and forces it to if it doesn't. Returns once it is gone.
  func stop() async
}

enum HostExit: Hashable, Sendable {
  case exited(code: Int32)
  case killed(signal: Int32)

  var reason: String {
    switch self {
    case .exited(let code): "The host exited with code \(code)."
    case .killed(let signal): "The host was killed by signal \(signal)."
    }
  }
}
