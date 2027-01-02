/// How long to wait before each new attempt to connect. Waits grow until a connection makes progress, then start short again.
struct ReconnectWait {
  enum ConnectionEnd: Equatable {
    case dropped
    /// The copy couldn't be continued from its last event, which has this sequence number, or 0 if it has no events.
    case stuck(after: Int)
  }

  static let shortest = Duration.milliseconds(250)
  static let longest = Duration.seconds(5)

  private var upcoming = Self.shortest
  private var lastEnd = ConnectionEnd.dropped

  /// Call only for a connection that was established, not for a failed attempt.
  mutating func connectionEnded(_ end: ConnectionEnd) {
    let isStuckAtSameEvent = end != .dropped && end == lastEnd
    if !isStuckAtSameEvent { upcoming = Self.shortest }
    lastEnd = end
  }

  mutating func next() -> Duration {
    defer { upcoming = min(upcoming * 2, Self.longest) }
    return upcoming
  }
}
