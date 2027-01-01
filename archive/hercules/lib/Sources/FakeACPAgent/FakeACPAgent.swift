import ACP
import Foundation

/// A stand-in ACP agent for tests: replays a scripted JSON-RPC exchange over stdin and stdout. Its
/// maintainer-only record mode captures a real agent's exchange and converts it into a script.
///
///     FakeACPAgent --script <path> [--pids <path>]
///     FakeACPAgent --record <directory> -- <command> [<argument>…]
///     FakeACPAgent --convert <capture>…
///
/// The script and capture formats and the exit statuses are documented in README.md.
@main
enum FakeAgent {
    /// The script didn't match what the client sent.
    static let mismatchStatus: Int32 = 2
    /// The arguments, the script file or a capture are invalid.
    static let usageStatus: Int32 = 64

    static let usage = """
        usage: FakeACPAgent --script <path> [--pids <path>]
               FakeACPAgent --record <directory> -- <command> [<argument>…]
               FakeACPAgent --convert <capture>…
        """

    static func main() {
        let arguments = CommandLine.arguments
        switch arguments.dropFirst().first {
        case "--record":
            let rest = Array(arguments.dropFirst(2))
            guard rest.count >= 3, rest[1] == "--" else { fail(usageStatus, usage) }
            Recorder.run(into: URL(fileURLWithPath: rest[0]), command: Array(rest.dropFirst(2)))
        case "--convert":
            convert(arguments.dropFirst(2).map { URL(fileURLWithPath: $0) })
        default:
            replay(arguments)
        }
    }

    /// Writes the script converted from `captures` to stdout.
    static func convert(_ captures: [URL]) -> Never {
        guard !captures.isEmpty else { fail(usageStatus, usage) }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            FileHandle.standardOutput.write(try encoder.encode(Capture.script(from: captures)) + Data("\n".utf8))
        } catch {
            fail(usageStatus, "can't convert: \(error)")
        }
        exit(0)
    }

    static func replay(_ arguments: [String]) {
        guard let flag = arguments.firstIndex(of: "--script"), flag + 1 < arguments.count else {
            fail(usageStatus, usage)
        }
        if let pids = arguments.firstIndex(of: "--pids") {
            guard pids + 1 < arguments.count else {
                fail(usageStatus, usage)
            }
            recordProcessID(in: URL(fileURLWithPath: arguments[pids + 1]))
        }
        let url = URL(fileURLWithPath: arguments[flag + 1])
        let script: Script
        do {
            script = try Script(contentsOf: url)
        } catch {
            fail(usageStatus, "invalid script: \(error)")
        }
        var replay = Replay()
        if script.launches.count == 1 {
            replay.run(script.launches[0])
        } else {
            let launch = countLaunch(of: url)
            guard launch < script.launches.count else {
                fail(mismatchStatus, "launch \(launch + 1): the script has only \(script.launches.count) launches")
            }
            replay.run(script.launches[launch], launch: launch)
        }
    }

    /// Counts a start of the agent on the script at `url`, in a file beside it, and returns how many
    /// starts came before this one.
    static func countLaunch(of url: URL) -> Int {
        let counter = url.appendingPathExtension("launches")
        let earlier = (try? String(contentsOf: counter, encoding: .utf8)).flatMap { Int($0) } ?? 0
        do {
            try String(earlier + 1).write(to: counter, atomically: true, encoding: .utf8)
        } catch {
            fail(usageStatus, "can't count launches in \(counter.path): \(error)")
        }
        return earlier
    }

    /// Appends this process's id to the file at `url`, one line per start.
    static func recordProcessID(in url: URL) {
        let earlier = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        do {
            try (earlier + "\(getpid())\n").write(to: url, atomically: true, encoding: .utf8)
        } catch {
            fail(usageStatus, "can't record the process id in \(url.path): \(error)")
        }
    }

    static func fail(_ status: Int32, _ message: String) -> Never {
        FileHandle.standardError.write(Data("FakeACPAgent: \(message)\n".utf8))
        exit(status)
    }
}

/// Plays a launch's steps in order, one blocking read or write at a time.
struct Replay {
    /// The ID of the latest request received for each method, which `respond` steps answer.
    private var requestIDs: [String: JSONValue] = [:]

    /// Plays `steps`; `launch` is which of a script's launches they are, for diagnostics.
    mutating func run(_ steps: [Script.Step], launch: Int? = nil) -> Never {
        for (index, step) in steps.enumerated() {
            let label = (launch.map { "launch \($0 + 1), " } ?? "") + "step \(index + 1) (\(step.summary))"
            switch step {
            case .expectRequest(let method, let params):
                let message = receive(label)
                guard
                    message["method"] == .string(method),
                    let id = message["id"],
                    matches(params, message["params"])
                else { mismatch(label, message) }
                requestIDs[method] = id

            case .expectNotification(let method, let params):
                let message = receive(label)
                guard
                    message["method"] == .string(method),
                    message["id"] == nil,
                    matches(params, message["params"])
                else { mismatch(label, message) }

            case .expectResponse(let id, let result, let error):
                let message = receive(label)
                guard
                    message["method"] == nil,
                    matches(id, message["id"]),
                    matches(result, message["result"]),
                    matches(error, message["error"])
                else { mismatch(label, message) }

            case .respond(let method, let result, let error):
                guard let id = requestIDs[method] else {
                    FakeAgent.fail(FakeAgent.mismatchStatus, "\(label): no \(method) request has been received")
                }
                var response: [String: JSONValue] = ["jsonrpc": "2.0", "id": id]
                response["result"] = result
                response["error"] = error
                send(.object(response))

            case .notify(let method, let params):
                var notification: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
                notification["params"] = params
                send(.object(notification))

            case .request(let id, let method, let params):
                var request: [String: JSONValue] = ["jsonrpc": "2.0", "id": id, "method": .string(method)]
                request["params"] = params
                send(.object(request))

            case .sendRaw(let line):
                write(Data((line + "\n").utf8))

            case .exit(let status, let stderr):
                if let stderr {
                    FileHandle.standardError.write(Data((stderr + "\n").utf8))
                }
                exit(status)

            case .hang:
                hang()
            }
        }

        // The script is done; a well-behaved agent exits when the client closes its input.
        if let line = readLine() {
            FakeAgent.fail(FakeAgent.mismatchStatus, "unexpected message after the script ended: \(line)")
        }
        exit(0)
    }

    /// Reads the next message, skipping blank lines.
    private func receive(_ label: String) -> JSONValue {
        while let line = readLine() {
            if line.allSatisfy(\.isWhitespace) { continue }
            guard let message = try? JSONValue(parsing: Data(line.utf8)) else {
                FakeAgent.fail(FakeAgent.mismatchStatus, "\(label): received a line that isn't JSON: \(line)")
            }
            return message
        }
        FakeAgent.fail(FakeAgent.mismatchStatus, "\(label): input ended while waiting")
    }

    private func mismatch(_ label: String, _ message: JSONValue) -> Never {
        let text = (try? message.serialized()).map { String(decoding: $0, as: UTF8.self) } ?? "\(message)"
        FakeAgent.fail(FakeAgent.mismatchStatus, "\(label): received \(text)")
    }

    private func send(_ message: JSONValue) {
        guard let data = try? message.serialized() else {
            FakeAgent.fail(FakeAgent.usageStatus, "can't serialize \(message)")
        }
        write(data + Data("\n".utf8))
    }

    private func write(_ data: Data) {
        FileHandle.standardOutput.write(data)
    }

    /// Stops responding without exiting: input is read and ignored, even past its end, until the
    /// process is killed.
    private func hang() -> Never {
        while readLine() != nil {}
        while true {
            sleep(60)
        }
    }
}

/// Whether `actual` contains `pattern`: objects need at least the pattern's members, arrays match
/// element by element at the same length, numbers compare by value, and anything else must be equal.
/// A missing pattern matches anything, and a `null` member matches a member that's absent.
func matches(_ pattern: JSONValue?, _ actual: JSONValue?) -> Bool {
    guard let pattern else { return true }
    guard let actual else { return false }
    switch (pattern, actual) {
    case (.object(let expected), .object(let object)):
        return expected.allSatisfy { key, value in
            guard let member = object[key] else { return value == .null }
            return matches(value, member)
        }
    case (.array(let expected), .array(let array)):
        return expected.count == array.count && zip(expected, array).allSatisfy { matches($0, $1) }
    case (.int(let expected), .double(let value)):
        return Double(expected) == value
    case (.double(let expected), .int(let value)):
        return expected == Double(value)
    default:
        return pattern == actual
    }
}
