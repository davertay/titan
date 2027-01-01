import ACP
import Foundation

/// Record mode: stands between a client and a real ACP agent, passes every line through unchanged, and
/// appends each one to a capture file that ``Capture/script(from:)`` converts into a script.
///
///     FakeACPAgent --record <directory> -- <command> [<argument>…]
///
/// The capture format is documented in README.md.
enum Recorder {
    /// Starts `command` (looked up on `PATH`) and relays between it and this process's stdin and stdout
    /// until it exits, then exits with its status. Its stderr passes straight through.
    static func run(into directory: URL, command: [String]) -> Never {
        // A client or agent that has gone away fails the write instead of terminating the recording.
        signal(SIGPIPE, SIG_IGN)
        let capture: CaptureWriter
        do {
            capture = try CaptureWriter(in: directory, command: command)
        } catch {
            FakeAgent.fail(FakeAgent.usageStatus, "can't write a capture in \(directory.path): \(error)")
        }

        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        agent.arguments = command
        let input = Pipe()
        let output = Pipe()
        agent.standardInput = input
        agent.standardOutput = output
        do {
            try agent.run()
        } catch {
            FakeAgent.fail(FakeAgent.usageStatus, "can't start \(command[0]): \(error)")
        }

        let agentInput = input.fileHandleForWriting
        Thread.detachNewThread {
            while let line = readLine() {
                capture.append(line, from: .client)
                try? agentInput.write(contentsOf: Data((line + "\n").utf8))
            }
            capture.append(["clientClosed": [:]])
            try? agentInput.close()
        }

        let agentOutput = output.fileHandleForReading
        var buffer = Data()
        // `availableData` returns as soon as anything arrives; `read(upToCount:)` would hold lines back
        // until it had the full count.
        while case let chunk = agentOutput.availableData, !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                let line = buffer[buffer.startIndex...newline]
                capture.append(String(decoding: line.dropLast(), as: UTF8.self), from: .agent)
                try? FileHandle.standardOutput.write(contentsOf: line)
                buffer.removeSubrange(buffer.startIndex...newline)
            }
        }
        if !buffer.isEmpty {
            capture.append(String(decoding: buffer, as: UTF8.self), from: .agent)
            try? FileHandle.standardOutput.write(contentsOf: buffer)
        }

        agent.waitUntilExit()
        let status = agent.terminationReason == .exit ? agent.terminationStatus : 128 + agent.terminationStatus
        capture.append(["agentExited": ["status": .int(Int(status))]])
        exit(status)
    }
}

/// Appends records to one capture file, one JSON object per line, as they happen, so a recording cut
/// short by a kill keeps everything before it.
final class CaptureWriter: @unchecked Sendable {
    enum Side: String {
        case client, agent
    }

    private let file: FileHandle
    private let lock = NSLock()

    /// Creates `<started>-<pid>.jsonl` in `directory`, named so captures sort in the order they started,
    /// and writes the `recording` record.
    init(in directory: URL, command: [String]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let started = Date()
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.timeZone = TimeZone(identifier: "UTC")
        name.dateFormat = "yyyyMMdd'T'HHmmss.SSS"
        let url = directory.appending(path: "\(name.string(from: started))-\(getpid()).jsonl")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        file = try FileHandle(forWritingTo: url)
        append([
            "recording": [
                "command": .array(command.map(JSONValue.string)),
                "started": .string(started.formatted(.iso8601)),
            ],
        ])
    }

    /// Records a line one side wrote: as a message when it is JSON, verbatim otherwise. Blank lines,
    /// which both sides skip, aren't recorded.
    func append(_ line: String, from side: Side) {
        guard !line.allSatisfy(\.isWhitespace) else { return }
        if let message = try? JSONValue(parsing: Data(line.utf8)) {
            append([side.rawValue: message])
        } else {
            append([side.rawValue + "Raw": .string(line)])
        }
    }

    func append(_ record: JSONValue) {
        guard let data = try? record.serialized() else { return }
        lock.withLock {
            try? file.write(contentsOf: data + Data("\n".utf8))
        }
    }
}
