import ClientProtocol
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

/// Uses the compiled Harness Host with its echo driver.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct RoundTripTests {
  @Test
  func promptsInOneSessionShareHostProcess() async throws {
    let port = try freePort()
    let environment = testEnvironment(port: port).merging(["TITAN_HOST_EXECUTABLE": try compiledHost().path]) { $1 }
    let titand = try await startTitand(port: port, environment: environment)

    let first = try Executable("titanctl", ["prompt", "hi"], environment: testEnvironment(port: port))
    #expect(await first.exitStatus() == 0)
    let firstOutput = first.output()
    #expect(firstOutput.stdout == "hi\n")
    let sessionID = try #require(firstOutput.stderr.wholeMatch(of: /Session: (\S+)\n/)?.1)
    let hosts = try childProcesses(of: titand.pid)
    #expect(hosts.count == 1)

    let second = try Executable("titanctl", ["prompt", "--session", String(sessionID), "hi  again"], environment: testEnvironment(port: port))
    #expect(await second.exitStatus() == 0)
    #expect(second.output().stdout == "hi  again\n")
    #expect(try childProcesses(of: titand.pid) == hosts)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    #expect(try await client.status().hosts == 1)

    let host = try #require(hosts.first)
    let arguments = try run("/bin/ps", "-ww", "-o", "command=", "-p", host)
    let argumentsAndEnvironment = try run("/bin/ps", "-E", "-ww", "-o", "command=", "-p", host)
    let hostToken = try #require(argumentsAndEnvironment.firstMatch(of: /TITAN_HOST_TOKEN=(\S+)/)?.1)
    #expect(arguments.contains(sessionID))
    #expect(!arguments.contains(hostToken))
    #expect(!argumentsAndEnvironment.contains(testToken.rawValue))
    #expect(!argumentsAndEnvironment.contains("TITAN_CLIENT_TOKEN"))

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let log = titand.output().all
    #expect(log.contains(sessionID))
    #expect(!log.contains(hostToken))
    #expect(!log.contains(testToken.rawValue))
  }

  @Test
  func hostDialsPortActuallyBound() async throws {
    let environment = ["TITAN_HOST_EXECUTABLE": try compiledHost().path]
    let log = LogRecorder()
    try await withRunningDaemon(logger: log.logger) { settings, onRunning in
      Daemon(settings: settings, environment: environment, logger: log.logger, onRunning: onRunning)
    } body: { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      #expect(try await client.sendPrompt("hi", sessionID: sessionID).reduce("", +) == "hi")
    }
  }

  @Test
  func stderrOfHostReachesDaemonLogWithSessionID() async throws {
    let script = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: script) }
    // An unknown driver makes the real host print an error.
    let host = try compiledHost().path
    try Data("#!/bin/sh\nexec '\(host)' \"$1\" \"$2\" \"$3\" \"$4\" --driver missing\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

    let log = LogRecorder()
    let environment = ["TITAN_HOST_EXECUTABLE": script.path]
    try await withRunningDaemon(logger: log.logger) { settings, onRunning in
      Daemon(settings: settings, environment: environment, logger: log.logger, onRunning: onRunning)
    } body: { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let starting = Task { try await client.startSession() }
      while !log.text.contains(#"unknown driver "missing""#) {
        try await Task.sleep(for: .milliseconds(5))
      }
      starting.cancel()
      await client.close()
    }
    let line = try #require(log.text.split(separator: "\n").first { $0.contains("unknown driver") })
    #expect(line.contains(/"session": [0-9A-F-]{36}/))
  }

  private func childProcesses(of pid: Int32) throws -> [String] {
    try run("/usr/bin/pgrep", "-P", "\(pid)").split(separator: "\n").map(String.init)
  }

  private func run(_ path: String, _ arguments: String...) throws -> String {
    let process = Process()
    let stdout = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.standardOutput = stdout
    try process.run()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: output, as: UTF8.self)
  }
}

private func compiledHost() throws -> URL {
  let repository = (1...4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
  let host = repository.appending(path: "host/dist/harness-host")
  guard FileManager.default.isExecutableFile(atPath: host.path) else { throw HostNotCompiled(path: host.path) }
  return host
}

private struct HostNotCompiled: Error, CustomStringConvertible {
  let path: String
  var description: String { "There is no compiled Harness Host at \(path). Run `make host` from the repo root." }
}
