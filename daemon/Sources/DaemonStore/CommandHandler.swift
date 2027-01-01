import DaemonEvents

/// Decides what one type of command does.
public protocol CommandHandler<Command>: Sendable {
  associatedtype Command: DaemonCommand

  /// Throw a `CommandRefusal` to undo everything done here and save the refusal. After any other error, a retry runs again.
  ///
  /// Every other write waits for this, so never wait for a host, a process or the network.
  func handle(_ command: Command, in transaction: EventTransaction) throws -> Command.Result
}

extension CommandHandler {
  var commandType: Command.Type { Command.self }
}
