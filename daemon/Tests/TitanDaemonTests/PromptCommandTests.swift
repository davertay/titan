import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct PromptCommandTests {
  private let launcher = FakeSessionLauncher()

  @Test
  func printsReplyAsItArrivesAndContinuesSession() async throws {
    try await withDaemon(launcher: launcher) { port in
      let first = try titanctl(["prompt", "hi"], port: port)
      let session = try await launcher.nextSession()
      #expect(try await session.nextPrompt() == "hi")
      session.reply("one ")
      #expect(try await first.nextStdout() == "one ")
      session.reply("two")
      #expect(try await first.nextStdout() == "two")
      session.completeTurn()
      #expect(await first.exitStatus() == 0)
      let firstOutput = first.output()
      #expect(firstOutput.stdout == "\n")
      #expect(firstOutput.stderr == "Session: session-1\n")

      let second = try titanctl(["prompt", "--session", session.id, "again"], port: port)
      #expect(try await session.nextPrompt() == "again")
      session.reply("three\n")
      session.completeTurn()
      #expect(await second.exitStatus() == 0)
      let secondOutput = second.output()
      #expect(secondOutput.stdout == "three\n")
      #expect(secondOutput.stderr.isEmpty)
    }
  }

  @Test
  func failedTurnKeepsPrintedTextAndSessionID() async throws {
    try await withDaemon(launcher: launcher) { port in
      let titanctl = try titanctl(["prompt", "hi"], port: port)
      let session = try await launcher.nextSession()
      _ = try await session.nextPrompt()
      session.reply("partial")
      session.failTurn(reason: "Out of ink")
      #expect(await titanctl.exitStatus() == 1)
      let output = titanctl.output()
      #expect(output.stdout == "partial\n")
      #expect(output.stderr == "Session: session-1\nError: \(failure("turnFailed", "The turn failed: Out of ink"))\n")
    }
  }

  @Test
  func reportsUnknownSession() async throws {
    try await withDaemon(launcher: launcher) { port in
      let titanctl = try titanctl(["prompt", "--session", "gone", "hi"], port: port)
      try await expectFailure(titanctl, "unknownSession", "No session with the ID \"gone\" is running. It may have ended.")
    }
  }

  @Test
  func reportsBusySession() async throws {
    try await withDaemon(launcher: launcher) { port in
      let first = try titanctl(["prompt", "hi"], port: port)
      let session = try await launcher.nextSession()
      _ = try await session.nextPrompt()

      let second = try titanctl(["prompt", "--session", session.id, "me too"], port: port)
      try await expectFailure(second, "busySession", "The session is still working on an earlier prompt.")

      session.completeTurn()
      #expect(await first.exitStatus() == 0)
    }
  }

  @Test
  func reportsFailedLaunch() async throws {
    try await withDaemon(launcher: FakeSessionLauncher(failure: AgentSessionError.ended(reason: "No host"))) { port in
      let titanctl = try titanctl(["prompt", "hi"], port: port)
      try await expectFailure(titanctl, "launchFailed", "The session ended: No host")
    }
  }

  private func titanctl(_ arguments: [String], port: Int) throws -> Executable {
    try Executable("titanctl", arguments, environment: testEnvironment(port: port))
  }

  private func expectFailure(_ titanctl: Executable, _ code: String, _ message: String) async throws {
    #expect(await titanctl.exitStatus() == 1)
    let output = titanctl.output()
    #expect(output.stdout.isEmpty)
    #expect(output.stderr == "Error: \(failure(code, message))\n")
  }

  private func failure(_ code: String, _ message: String) -> String {
    "The Titan daemon couldn't complete the request (\(code)): \(message)"
  }
}
