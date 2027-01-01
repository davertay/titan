import Darwin
import Foundation
import Subprocess
import System

/// An agent program to launch and speak JSON-RPC to over its stdin and stdout, one newline-delimited
/// message per line. The agent's stderr is kept as a ``StderrTail``.
public struct AgentProcess: Sendable {
    public var executable: URL
    public var arguments: [String]
    /// Set on top of the inherited environment.
    public var environment: [String: String]
    public var workingDirectory: URL?
    /// How long the agent gets to exit after its input closes, and again after `SIGTERM`, before
    /// `SIGKILL`.
    public var shutdownGrace: Duration

    public init(
        executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        workingDirectory: URL? = nil,
        shutdownGrace: Duration = .seconds(2)
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.shutdownGrace = shutdownGrace
    }

    /// Sets `SIGPIPE` to `SIG_IGN` once, process-wide, so writing to an agent that already exited
    /// fails with `EPIPE` instead of terminating us.
    private static let ensureSIGPIPEIgnored: Void = {
        signal(SIGPIPE, SIG_IGN)
    }()

    /// Launches the agent, runs `body` against a connection to it, then shuts it down: closes its
    /// input, waits `shutdownGrace` for it to exit, and escalates to `SIGTERM` and `SIGKILL` if it
    /// hasn't. Returns once the agent has exited. The agent's requests to the client go to
    /// `handleRequest`, its notifications to `handleNotification` as they arrive, and the end of its
    /// stderr to `stderr`.
    ///
    /// If the agent exits early or writes something that isn't JSON-RPC, requests in `body` throw a
    /// ``JSONRPCConnectionError`` rather than waiting forever.
    public func withConnection<T: Sendable>(
        handlingRequests handleRequest: @escaping JSONRPCConnection.RequestHandler = JSONRPCConnection.rejectingRequests,
        handlingNotifications handleNotification: @escaping JSONRPCConnection.NotificationHandler = { _ in },
        stderr: StderrTail = StderrTail(),
        _ body: (JSONRPCConnection) async throws -> T
    ) async throws -> T {
        Self.ensureSIGPIPEIgnored
        let environment = environment
            .reduce(into: [Environment.Key: String?]()) { $0[Environment.Key(stringLiteral: $1.key)] = $1.value }
        var platformOptions = PlatformOptions()
        // Used when the calling task is cancelled; swift-subprocess appends the final SIGKILL.
        platformOptions.teardownSequence = [.gracefulShutDown(allowedDurationToNextStep: shutdownGrace)]

        let execution = try await Subprocess.run(
            .path(FilePath(executable.path)),
            arguments: Arguments(arguments),
            environment: .inherit.updating(environment),
            workingDirectory: workingDirectory.map { FilePath($0.path) },
            platformOptions: platformOptions,
            input: .inputWriter,
            output: .sequence,
            error: .sequence
        ) { execution in
            let connection = JSONRPCConnection(requestHandler: handleRequest, notificationHandler: handleNotification)
            let (agentOutputEnded, agentOutputEndedSink) = AsyncStream<Void>.makeStream()
            async let writing: Void = Self.write(connection.outgoing, to: execution.standardInputWriter)
            async let reading: Void = Self.read(execution.standardOutput, into: connection, then: agentOutputEndedSink)
            // Drained concurrently so a chatty agent can't fill the pipe and wedge itself.
            async let collectingStderr: Void = Self.collect(execution.standardError, into: stderr)

            let outcome: Result<T, any Error>
            do {
                outcome = .success(try await body(connection))
            } catch {
                outcome = .failure(error)
            }

            // Stopping the connection ends `outgoing`, so the writer closes the agent's input.
            await connection.close()
            if await !Self.finishes(agentOutputEnded, within: shutdownGrace) {
                await execution.teardown(using: [.gracefulShutDown(allowedDurationToNextStep: shutdownGrace)])
            }
            _ = await (writing, reading, collectingStderr)
            return try outcome.get()
        }
        return execution.closureResult
    }

    /// Writes each outgoing message to the agent's stdin, then closes it once the connection stops.
    private static func write(_ outgoing: AsyncStream<Data>, to input: StandardInputWriter) async {
        for await line in outgoing {
            // A failed write means the agent has gone; the reader reports that when its output ends.
            do { _ = try await input.write(Array(line)) } catch { break }
        }
        try? await input.finish()
    }

    /// Splits the agent's stdout into lines for the connection, and reports the end of its output. A
    /// final line without a newline is still delivered.
    private static func read(
        _ output: SubprocessOutputSequence,
        into connection: JSONRPCConnection,
        then outputEnded: AsyncStream<Void>.Continuation
    ) async {
        var buffer = Data()
        do {
            for try await chunk in output {
                // Only the new bytes are searched, so a long line arriving over many chunks isn't
                // rescanned from its start each time.
                var scanFrom = buffer.endIndex
                var lineStart = buffer.startIndex
                chunk.withUnsafeBytes { buffer.append(contentsOf: $0) }
                while let newline = buffer[scanFrom...].firstIndex(of: UInt8(ascii: "\n")) {
                    let line = buffer[lineStart..<newline]
                    if !line.allSatisfy(Self.isWhitespace) { await connection.receive(Data(line)) }
                    lineStart = newline + 1
                    scanFrom = lineStart
                }
                buffer.removeSubrange(buffer.startIndex..<lineStart)
            }
        } catch {
            // A read error ends the agent's output as surely as EOF does.
        }
        if !buffer.allSatisfy(Self.isWhitespace) { await connection.receive(buffer) }
        await connection.receiveEndOfInput()
        outputEnded.finish()
    }

    private static func collect(_ output: SubprocessOutputSequence, into tail: StderrTail) async {
        do {
            for try await chunk in output {
                chunk.withUnsafeBytes { tail.append($0) }
            }
        } catch {
            // Whatever arrived before the read error is still in the tail.
        }
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r")
    }

    /// Whether `stream` finishes within `duration`. `false` when the calling task is cancelled.
    private static func finishes(_ stream: AsyncStream<Void>, within duration: Duration) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in stream {}
                return !Task.isCancelled
            }
            group.addTask {
                try? await Task.sleep(for: duration)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
