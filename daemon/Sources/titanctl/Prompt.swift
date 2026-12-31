import ArgumentParser
import DaemonClient
import Foundation

struct Prompt: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    abstract: "Send a prompt to an agent session and print the reply as it arrives.",
    discussion: "Starts a new session and prints its ID on stderr, unless --session is given."
  )

  @Option(name: .customLong("session"), help: ArgumentHelp("Continue this session.", valueName: "id"))
  var sessionID: String?

  @Argument(help: "The prompt to send.")
  var text: String

  func run() async throws {
    let client = try await DaemonClient.connect()
    if let sessionID {
      try await printReply(from: client, sessionID: sessionID)
    } else {
      try await printReply(from: client, sessionID: startSession(with: client))
    }
    await client.close()
  }

  private func startSession(with client: DaemonClient) async throws -> String {
    let id = try await client.startSession()
    try FileHandle.standardError.write(contentsOf: Data("Session: \(id)\n".utf8))
    return id
  }

  /// Writes past `print`'s buffer, which would hold text back when stdout isn't a terminal.
  private func printReply(from client: DaemonClient, sessionID: String) async throws {
    var needsNewline = false
    defer { if needsNewline { try? FileHandle.standardOutput.write(contentsOf: Data("\n".utf8)) } }
    for try await text in await client.sendPrompt(self.text, sessionID: sessionID) {
      try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
      if let last = text.last { needsNewline = !last.isNewline }
    }
  }
}
