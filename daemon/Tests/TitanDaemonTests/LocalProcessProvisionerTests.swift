import Foundation
import Testing

@testable import TitanDaemon

/// Launches shell scripts in place of the host.
@Suite(.timeLimit(.minutes(1)))
final class LocalProcessProvisionerTests {
  private let script = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let credentials = HostCredentials(sessionID: "s1", token: .random())
  private let log = LogRecorder()

  deinit {
    try? FileManager.default.removeItem(at: script)
  }

  @Test
  func passesDialBackSettings() async throws {
    try await launch(#"echo "$# arguments: $*" >&2"#)
    try await waitForLog("6 arguments: --daemon ws://127.0.0.1:4321/host --session s1 --driver echo")
  }

  @Test
  func replacesTitanVariablesWithHostToken() async throws {
    let environment = [
      "TITAN_CLIENT_TOKEN": testToken.rawValue, "TITAN_PORT": "4321", "TITAN_HOST_TOKEN": "stale", "TITAN_LATER": "x", "KEPT": "yes",
    ]
    try await launch(
      """
      [ ${#TITAN_HOST_TOKEN} = 64 ] && echo "has token" >&2
      /usr/bin/env >&2
      echo done >&2
      """,
      environment: environment
    )
    try await waitForLog("Host stderr: done")
    #expect(log.text.contains("has token"))
    #expect(log.text.contains("KEPT=yes"))
    let names = log.text.matches(of: /TITAN_\w+/).map { String($0.output) }
    #expect(names == ["TITAN_HOST_TOKEN"])
    #expect(!log.text.contains(testToken.rawValue))
  }

  @Test
  func logsStderrByLineWithSessionID() async throws {
    try await launch(#"printf 'first\n\nsec' >&2; sleep 0.1; printf 'ond\nlast' >&2"#)
    try await waitForLog("last")
    let lines = log.text.split(separator: "\n").filter { $0.contains("Host stderr") }
    #expect(lines == ["first", "second", "last"].map { #"info Host stderr: \#($0) ["session": s1]"# })
  }

  @Test
  func neverLogsToken() async throws {
    try await launch(#"echo "token: $TITAN_HOST_TOKEN." >&2"#)
    try await waitForLog("token: <token>.")
    #expect(!log.text.contains(credentials.token.rawValue))
  }

  @Test(arguments: ["yes | head -c 300000 >&2", "head -c 300000 /dev/zero | tr '\\0' x >&2"])
  func drainsMoreThanPipeHolds(output: String) async throws {
    try await launch("\(output); echo; echo done >&2")
    try await waitForLog("done")
  }

  @Test
  func reportsProgramThatCannotRun() async throws {
    try Data("not a program".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let provisioner = try provisioner(environment: [:])
    try FileManager.default.removeItem(at: script)
    let error = await #expect(throws: HostLaunchError.self) { try await provisioner.launch(self.credentials) }
    #expect(error?.localizedDescription.contains(script.path) == true)
    #expect(error?.localizedDescription.contains(credentials.token.rawValue) == false)
  }

  private func launch(_ body: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"]) async throws {
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    try await provisioner(environment: environment).launch(credentials)
  }

  private func provisioner(environment: [String: String]) throws -> LocalProcessProvisioner {
    let port = ListeningPort()
    port.set(4321)
    return LocalProcessProvisioner(
      executable: try HostExecutable(environment: ["TITAN_HOST_EXECUTABLE": script.path], daemon: nil),
      environment: environment,
      port: port,
      logger: log.logger
    )
  }

  /// Runs until the suite's time limit if the text never appears.
  private func waitForLog(_ text: String) async throws {
    while !log.text.contains(text) {
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
