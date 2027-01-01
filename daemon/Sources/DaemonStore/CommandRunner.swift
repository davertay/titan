import ClientProtocol
import DaemonEvents
import Dependencies
import Foundation
import IssueReporting
import JSONCoding
import SQLiteData

/// Runs each command ID once. A result and the number of its last event, or a `CommandRefusal`, is saved, and a retry gets it back.
///
/// Any other error undoes the command's changes and saves nothing, so a retry runs again. Reusing a saved ID with a different name
/// or content throws `CommandRunnerError.reusedID`, and leaves the saved outcome as it is.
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

  /// Decodes and runs a command as a client sent it, and returns its result as JSON.
  ///
  /// Throws a `CommandRefusal` if the command is refused, or a `CommandRunnerError` if it is unknown or unreadable.
  public func run(_ command: ClientCommand.FeatureCommand, id: String) async throws -> CommandAccepted<JSONValue> {
    guard let handler = handlers[command.name] else { throw CommandRunnerError.unknownCommand(command.name) }
    return try await run(command, as: handler.commandType, id: id)
  }

  private func run<Command: DaemonCommand>(
    _ command: ClientCommand.FeatureCommand,
    as type: Command.Type,
    id: String
  ) async throws -> CommandAccepted<JSONValue> {
    guard let decoded = try? command.content.decoded(as: type) else { throw CommandRunnerError.unreadableCommand(command.name) }
    let accepted = try await run(decoded, content: command.content, id: id)
    return CommandAccepted(result: try JSONValue(encoding: accepted.result), lastEvent: accepted.lastEvent)
  }

  /// Throws a `CommandRefusal` if the command is refused.
  ///
  /// - Parameter id: Created by the client.
  public func run<Command: DaemonCommand>(_ command: Command, id: String) async throws -> CommandAccepted<Command.Result> {
    try await run(command, content: JSONValue(encoding: command), id: id)
  }

  /// - Parameter content: The command as it was sent. Encoding `command` again could differ after an update, and make a retry look new.
  private func run<Command: DaemonCommand>(
    _ command: Command,
    content: JSONValue,
    id: String
  ) async throws -> CommandAccepted<Command.Result> {
    guard let handler = handlers[Command.name] as? any CommandHandler<Command> else {
      let error = CommandRunnerError.unlistedType(String(reflecting: Command.self))
      reportIssue(error.localizedDescription)
      throw error
    }
    let contentHash = try CommandRecord.hash(of: content)
    let (outcome, lastEvent) = try await eventLog.write { transaction in
      if let saved = try CommandRecord.find(id).fetchOne(transaction.db) {
        guard saved.command == Command.name, saved.contentHash == contentHash else {
          throw CommandRunnerError.reusedID(id, savedCommand: saved.command)
        }
        guard let outcome = try? JSONDecoder().decode(CommandOutcome<Command.Result>.self, from: Data(saved.outcome.utf8)) else {
          throw CommandRunnerError.unreadableResult(id, command: saved.command)
        }
        return (outcome, saved.lastEvent)
      }
      let outcome = try handler.outcome(of: command, in: transaction)
      let json = String(decoding: try JSONEncoder().encode(outcome), as: UTF8.self)
      @Dependency(\.date.now)
      var now
      try CommandRecord.insert {
        CommandRecord(
          commandID: id,
          command: Command.name,
          contentHash: contentHash,
          outcome: json,
          lastEvent: transaction.lastEvent,
          createdAt: now
        )
      }
      .execute(transaction.db)
      return (outcome, transaction.lastEvent)
    }
    switch outcome {
    case .result(let result): return CommandAccepted(result: result, lastEvent: lastEvent)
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
