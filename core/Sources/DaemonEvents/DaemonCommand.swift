/// A request to change the daemon's state.
public protocol DaemonCommand: Codable, Sendable {
  /// Says that the command was accepted, not that the work it started has finished.
  associatedtype Result: Codable & Sendable

  /// Identifies the type in messages and saved results, such as `turn.start`. Never change one that has shipped.
  static var name: String { get }
}
