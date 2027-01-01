import Foundation
import Subprocess
import System

/// What a finished process left behind.
public struct ProcessOutput: Equatable, Sendable {
    /// The exit code; non-zero for a process ended by a signal.
    public var status: Int32
    public var standardOutput: String
    public var standardError: String

    public init(status: Int32 = 0, standardOutput: String = "", standardError: String = "") {
        self.status = status
        self.standardOutput = standardOutput
        self.standardError = standardError
    }
}

/// Runs a program to completion and collects its output. Tests stub it to check behaviour without the
/// real program.
public struct ProcessRunner: Sendable {
    /// Runs `executable` with `arguments` and `environment` set on top of the app's, in `directory` when
    /// one is given and the app's own otherwise. Throws when the program can't be started or doesn't
    /// finish in time.
    public var run: @Sendable (
        _ executable: URL, _ arguments: [String], _ environment: [String: String], _ directory: URL?
    ) async throws -> ProcessOutput

    public init(
        run: @escaping @Sendable (
            _ executable: URL, _ arguments: [String], _ environment: [String: String], _ directory: URL?
        ) async throws -> ProcessOutput
    ) {
        self.run = run
    }

    /// Runs real processes, ending any that outlive `timeout` so a stuck program can't hang its caller.
    public static func live(timeout: Duration = .seconds(30)) -> ProcessRunner {
        ProcessRunner { executable, arguments, environment, directory in
            try await withThrowingTaskGroup(of: ProcessOutput?.self) { group in
                group.addTask {
                    let result = try await Subprocess.run(
                        .path(FilePath(executable.path)),
                        arguments: Arguments(arguments),
                        environment: .inherit.updating(
                            environment.reduce(into: [Environment.Key: String?]()) {
                                $0[Environment.Key(stringLiteral: $1.key)] = $1.value
                            }
                        ),
                        workingDirectory: directory.map { FilePath($0.path) },
                        output: .string(limit: 1 << 20),
                        error: .string(limit: 1 << 20)
                    )
                    let status: Int32 = switch result.terminationStatus {
                    case .exited(let code): code
                    case .signaled(let signal): 128 + signal
                    }
                    return ProcessOutput(
                        status: status,
                        standardOutput: result.standardOutput,
                        standardError: result.standardError
                    )
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return nil
                }
                // Cancelling the loser ends the process if it is still running.
                defer { group.cancelAll() }
                guard let output = try await group.next() ?? nil else {
                    throw ProcessTimedOut(executable: executable, timeout: timeout)
                }
                return output
            }
        }
    }
}

/// A process that didn't finish within its time limit.
public struct ProcessTimedOut: Error, LocalizedError, Equatable {
    public var executable: URL
    public var timeout: Duration

    public var errorDescription: String? {
        "\(executable.path) didn't finish within \(timeout.formatted(.units(allowed: [.seconds])))."
    }
}
