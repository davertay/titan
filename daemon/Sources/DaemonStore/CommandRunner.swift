import ClientProtocol
import DaemonEvents
import Dependencies
import Foundation
import IssueReporting
import JSONCoding
import SQLiteData

/// Runs each command ID once, and answers a retry with the saved outcome.
public struct CommandRunner: Sendable {
  private let eventLog: EventLog
  private let handlers: [String: any CommandHandler]

  /// - Parameter handlers: One for every type of command that can run. Throws if two commands have the same name, or one has a reserved name.
  public init(eventLog: EventLog, handlers: [any CommandHandler]) throws(CommandRunnerSetupError) {
    var handlersByName: [String: any CommandHandler] = [:]
    for handler in handlers {
      let name = handler.commandType.name
      guard !ClientCommand.reservedNames.contains(name) else { throw .reservedName(name) }
      guard handlersByName.updateValue(handler, forKey: name) == nil else { throw .duplicateName(name) }
    }
    self.eventLog = eventLog
    self.handlers = handlersByName
  }

  /// Like the other `run`, for a command as a client sent it. Returns the result as JSON.
  ///
  /// Throws a `CommandRunnerError`, and saves nothing, if the command is unknown or unreadable, or if its ID belongs to a different command.
  public func run(_ command: ClientCommand.FeatureCommand, id: String) async throws -> JSONValue {
    guard let handler = handlers[command.name] else { throw CommandRunnerError.unknownCommand(command.name) }
    return try await run(command, as: handler.commandType, id: id)
  }

  private func run<Command: DaemonCommand>(_ command: ClientCommand.FeatureCommand, as type: Command.Type, id: String) async throws -> JSONValue {
    guard let decoded = try? command.content.decoded(as: type) else { throw CommandRunnerError.unreadableCommand(command.name) }
    return try JSONValue(encoding: await run(decoded, id: id))
  }

  /// Throws a `CommandRefusal` if the command is refused, now or when it first ran. Throws `CommandRunnerError.reusedID` if the ID belongs to a
  /// different command. After any other error, a retry runs again.
  ///
  /// - Parameter id: Created by the client. Reusing one for a command with the same name returns the first outcome, even if the content
  ///   differs. Reusing one for a command with a different name throws, and leaves the saved outcome as it is.
  public func run<Command: DaemonCommand>(_ command: Command, id: String) async throws -> Command.Result {
    guard let handler = handlers[Command.name] as? any CommandHandler<Command> else {
      let error = CommandRunnerError.unlistedType(String(reflecting: Command.self))
      reportIssue(error.localizedDescription)
      throw error
    }
    let outcome = try await eventLog.write { transaction in
      if let saved = try CommandRecord.find(id).fetchOne(transaction.db) {
        guard saved.command == Command.name else { throw CommandRunnerError.reusedID(id, savedCommand: saved.command) }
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
