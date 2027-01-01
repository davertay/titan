import DaemonEvents
import Dependencies
import Foundation
import IssueReporting
import SQLiteData

/// Runs each command ID once, and answers a retry with the saved outcome.
public struct CommandRunner: Sendable {
  private let eventLog: EventLog
  private let handlers: [ObjectIdentifier: any CommandHandler]

  /// - Parameter handlers: One for every type of command that can run. Throws if two commands have the same name.
  public init(eventLog: EventLog, handlers: [any CommandHandler]) throws(CommandRunnerError) {
    var names: Set<String> = []
    var handlersByType: [ObjectIdentifier: any CommandHandler] = [:]
    for handler in handlers {
      let type = handler.commandType
      guard names.insert(type.name).inserted else { throw .duplicateName(type.name) }
      handlersByType[ObjectIdentifier(type)] = handler
    }
    self.eventLog = eventLog
    self.handlers = handlersByType
  }

  /// Throws a `CommandRefusal` if the command is refused, now or when it first ran. After any other error, a retry runs again.
  ///
  /// - Parameter id: Created by the client. Reusing one for a different command gets the earlier outcome.
  public func run<Command: DaemonCommand>(_ command: Command, id: String) async throws -> Command.Result {
    guard let handler = handlers[ObjectIdentifier(Command.self)] as? any CommandHandler<Command> else {
      let error = CommandRunnerError.unlistedType(String(reflecting: Command.self))
      reportIssue(error.localizedDescription)
      throw error
    }
    let outcome = try await eventLog.write { transaction in
      if let saved = try CommandRecord.find(id).fetchOne(transaction.db) {
        return try JSONDecoder().decode(CommandOutcome<Command.Result>.self, from: Data(saved.outcome.utf8))
      }
      let outcome = try handler.outcome(of: command, in: transaction)
      let json = String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
      @Dependency(\.date.now)
      var now
      try CommandRecord.insert {
        CommandRecord(commandID: id, command: Command.name, outcome: json, createdAt: now)
      }
      .execute(transaction.db)
      return outcome
    }
    switch outcome {
    case .result(let result): return result
    case .refusal(let refusal): throw refusal
    }
  }
}

extension CommandHandler {
  fileprivate func outcome(of command: Command, in transaction: EventTransaction) throws -> CommandOutcome<Command.Result> {
    do {
      return .result(try transaction.undoingOnError { try handle(command, in: transaction) })
    } catch let refusal as CommandRefusal {
      return .refusal(refusal)
    }
  }
}
