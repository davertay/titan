import Foundation
import Logging

/// A host running as a child process of the daemon.
final class LocalHostProcess: RunningHost {
  static let stopLimit = Duration.seconds(3)

  private let process: Process
  private let exited: Task<Void, Never>
  private let clock: any Clock<Duration>
  private let logger: Logger

  /// Runs the process, which must not have a termination handler of its own.
  init(running process: Process, clock: any Clock<Duration>, logger: Logger) throws {
    let (exit, continuation) = AsyncStream<Never>.makeStream()
    // Until it runs, the handler's reference to the process keeps the object alive.
    process.terminationHandler = { _ in
      process.terminationHandler = nil
      continuation.finish()
    }
    do {
      try process.run()
    } catch {
      process.terminationHandler = nil
      throw error
    }
    self.process = process
    self.exited = Task { for await _ in exit {} }
    self.clock = clock
    self.logger = logger
  }

  var pid: Int32 { process.processIdentifier }

  func waitUntilExit() async -> HostExit {
    await exited.value
    return process.terminationReason == .exit ? .exited(code: process.terminationStatus) : .killed(signal: process.terminationStatus)
  }

  func stop() async {
    guard process.isRunning else { return await exited.value }
    let killing = clock.after(Self.stopLimit) { [self] in
      guard process.isRunning else { return }
      logger.warning("Killing a host that ignored SIGTERM", metadata: ["pid": "\(pid)"])
      kill(pid, SIGKILL)
    }
    process.terminate()
    await exited.value
    killing.cancel()
  }
}
