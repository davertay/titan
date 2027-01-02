extension HostEvent {
  /// Whether no other event follows for the same command.
  public var isFinal: Bool {
    switch self {
    case .sessionStarted, .turnEnd, .error: true
    case .textDelta, .unknown: false
    }
  }
}
