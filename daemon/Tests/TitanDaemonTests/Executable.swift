import Foundation
import Testing

func testEnvironment(port: Int, host: URL? = nil) -> [String: String] {
  var environment = ["TITAN_PORT": "\(port)", "TITAN_CLIENT_TOKEN": testToken.rawValue]
  environment["TITAN_HOST_EXECUTABLE"] = host?.path
  return environment
}

/// A built program running as a child process. It is killed if the test drops it.
/// Unless the environment sets a home folder, it gets its own, so it can't find the user's real files. That folder is deleted with it.
final class Executable: Sendable {
  private let process = Process()
  private let temporaryHome = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let stdout = Pipe()
  private let stderr = Pipe()
  private let exited: AsyncStream<Int32>

  init(_ name: String, _ arguments: [String] = [], environment: [String: String]) throws {
    process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: name)
    process.arguments = arguments
    process.environment = environment.merging(["CFFIXED_USER_HOME": temporaryHome.path]) { given, _ in given }
    process.standardOutput = stdout
    process.standardError = stderr
    let (exited, continuation) = AsyncStream<Int32>.makeStream()
    self.exited = exited
    process.terminationHandler = { process in
      // A process killed by a signal reports the signal number, so negate it to tell the two apart.
      continuation.yield(process.terminationReason == .exit ? process.terminationStatus : -process.terminationStatus)
      continuation.finish()
    }
    try process.run()
  }

  deinit {
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
    }
    try? FileManager.default.removeItem(at: temporaryHome)
  }

  var pid: Int32 { process.processIdentifier }
  var isRunning: Bool { process.isRunning }

  func signal(_ signal: Int32) {
    kill(process.processIdentifier, signal)
  }

  func exitStatus() async -> Int32? {
    await exited.first { _ in true }
  }

  /// What the process printed. Waits until it has exited, and can be read only once.
  func output() -> Output {
    Output(stdout: Self.text(in: stdout), stderr: Self.text(in: stderr))
  }

  /// The next text on stdout, while the process is running. Later calls and `output()` don't repeat it.
  func nextStdout() async throws -> String {
    var descriptor = pollfd(fd: stdout.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    while poll(&descriptor, 1, 0) == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    return String(decoding: stdout.fileHandleForReading.availableData, as: UTF8.self)
  }

  private static func text(in pipe: Pipe) -> String {
    String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  }

  struct Output {
    var stdout: String
    var stderr: String
    var all: String { stdout + stderr }
  }
}

/// Starts `titand` and waits until it accepts connections.
func startTitand(_ arguments: [String] = [], port: Int, environment: [String: String]? = nil) async throws -> Executable {
  let titand = try Executable("titand", arguments, environment: environment ?? testEnvironment(port: port))
  while titand.isRunning {
    if let connection = tcpConnection(to: "127.0.0.1", port: port) {
      close(connection)
      return titand
    }
    try await Task.sleep(for: .milliseconds(20))
  }
  Issue.record("titand stopped early: \(titand.output().all)")
  throw CancellationError()
}
