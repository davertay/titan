import ClientProtocol
import DaemonEvents
import DaemonStore
import Foundation
import Logging

struct ClientRequestHandler: Sendable {
  typealias Send = @Sendable (ClientReply) async throws -> Void

  let status: any StatusReporting
  let sessions: RunningSessions
  let commands: CommandRunner
  let logger: Logger

  /// Sends any updates, then exactly one final message. Throws if sending fails or the task is cancelled.
  func handle(_ text: String, send: Send) async throws {
    let reply = try await finalReply(to: text, send: send)
    try await send(reply)
  }

  private func finalReply(to text: String, send: Send) async throws -> ClientReply {
    let data = Data(text.utf8)
    let request: ClientRequest
    do {
      request = try JSONDecoder().decode(ClientRequest.self, from: data)
    } catch {
      let id = try? JSONDecoder().decode(Envelope.self, from: data).id
      return .error(.init(id: id, code: .invalid, message: "The message isn't a valid request."))
    }

    switch request {
    case .query(let query):
      return reply(to: query)
    case .command(let command):
      return try await reply(to: command, send: send)
    case .unknown(let type, let id):
      return .error(.init(id: id, code: .unsupported, message: "This daemon doesn't know the message type \"\(type)\"."))
    }
  }

  private func reply(to query: ClientRequest.Query) -> ClientReply {
    switch query.query {
    case .status:
      .reply(.init(id: query.id, result: .status(status.status())))
    case .unknown(let type):
      .error(.init(id: query.id, code: .unsupported, message: "This daemon doesn't know the query \"\(type)\"."))
    }
  }

  private func reply(to command: ClientRequest.Command, send: Send) async throws -> ClientReply {
    switch command.command {
    case .startSession:
      await startSession(id: command.id)
    case .sendPrompt(let prompt):
      try await runTurn(prompt, id: command.id, send: send)
    case .featureCommand(let featureCommand):
      await run(featureCommand, id: command.id)
    }
  }

  private func run(_ command: ClientCommand.FeatureCommand, id: String) async -> ClientReply {
    do {
      return .reply(.init(id: id, result: .commandAccepted(try await commands.run(command, id: id))))
    } catch let refusal as CommandRefusal {
      return .error(.init(id: id, code: refusal.code, message: refusal.message))
    } catch let error as CommandRunnerError {
      switch error {
      case .unknownCommand: return .error(.init(id: id, code: .unsupported, message: error.localizedDescription))
      case .reusedID: return .error(.init(id: id, code: .reusedID, message: error.localizedDescription))
      case .unreadableCommand: return .error(.init(id: id, code: .invalid, message: error.localizedDescription))
      case .unreadableResult:
        logger.error("Can't read a command's saved result", metadata: ["command": "\(command.name)", "commandID": "\(id)"])
        return .error(.init(id: id, code: .unreadableResult, message: error.localizedDescription))
      case .unlistedType: return failure(of: command, id: id, error: error)
      }
    } catch {
      return failure(of: command, id: id, error: error)
    }
  }

  private func failure(of command: ClientCommand.FeatureCommand, id: String, error: any Error) -> ClientReply {
    logger.error("A command failed", metadata: ["command": "\(command.name)", "commandID": "\(id)", "reason": "\(error)"])
    return .error(.init(id: id, code: .commandFailed, message: "The command failed and changed nothing. The daemon's log has the reason."))
  }

  private func startSession(id: String) async -> ClientReply {
    do {
      let session = try await sessions.start()
      return .reply(.init(id: id, result: .sessionStarted(.init(sessionID: session.id))))
    } catch {
      return .error(.init(id: id, code: .launchFailed, message: error.localizedDescription))
    }
  }

  private func runTurn(_ prompt: ClientCommand.Prompt, id: String, send: Send) async throws -> ClientReply {
    let unknownSession = ClientReply.error(
      .init(id: id, code: .unknownSession, message: "No session with the ID \"\(prompt.sessionID)\" is running. It may have ended.")
    )
    guard let session = await sessions.session(id: prompt.sessionID) else { return unknownSession }

    let events: AsyncThrowingStream<AgentEvent, any Error>
    do {
      events = try await session.send(prompt.text)
    } catch AgentSessionError.ended {
      return unknownSession
    } catch AgentSessionError.busy {
      return .error(.init(id: id, code: .busySession, message: AgentSessionError.busy.localizedDescription))
    } catch {
      return .error(.init(id: id, code: .turnFailed, message: error.localizedDescription))
    }

    do {
      for try await event in events {
        switch event {
        case .text(let text): try await send(.update(.init(id: id, text: text)))
        }
      }
    } catch AgentSessionError.daemonRestarting {
      return .error(.init(id: id, code: .daemonRestarting, message: AgentSessionError.daemonRestarting.localizedDescription))
    } catch {
      return .error(.init(id: id, code: .turnFailed, message: error.localizedDescription))
    }
    // Cancellation also ends the stream without an error, which mustn't look like a completed turn.
    try Task.checkCancellation()
    return .reply(.init(id: id, result: .turnCompleted))
  }

  private struct Envelope: Decodable {
    var id: String
  }
}
