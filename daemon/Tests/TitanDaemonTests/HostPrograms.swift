import Foundation

func compiledHost() throws -> URL {
  let repository = (1...4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
  let host = repository.appending(path: "host/dist/harness-host")
  guard FileManager.default.isExecutableFile(atPath: host.path) else { throw HostNotCompiled(path: host.path) }
  return host
}

private struct HostNotCompiled: Error, CustomStringConvertible {
  let path: String
  var description: String { "There is no compiled Harness Host at \(path). Run `make host` from the repo root." }
}

/// The echo driver takes longer over this than the suites' time limit, so only a failure can end the turn.
let endlessPrompt = String(repeating: "a ", count: 8000)

/// A shell script that stands in for the host. The file is deleted when the test drops this.
final class HostScript: Sendable {
  /// Prints `ready` once it runs, then `ignored` for each SIGTERM.
  static let ignoringSIGTERM = "trap 'echo ignored >&2' TERM; echo ready >&2; while :; do sleep 0.01; done"

  let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  init(_ body: String) throws {
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }
}

func childProcesses(of pid: Int32) throws -> [Int32] {
  try run("/usr/bin/pgrep", "-P", "\(pid)").split(separator: "\n").compactMap { Int32($0) }
}

/// Runs a program and returns what it printed.
func run(_ path: String, _ arguments: String...) throws -> String {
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

/// Whether the process exists, including one that has exited but that its parent hasn't noticed yet.
func processExists(_ pid: Int32) -> Bool {
  kill(pid, 0) == 0
}
