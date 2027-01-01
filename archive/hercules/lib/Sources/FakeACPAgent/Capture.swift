import ACP
import Foundation

/// Converts captures written by record mode into a script the fake agent replays.
///
///     FakeACPAgent --convert <capture>…
///
/// What the agent wrote is kept verbatim; what the client wrote is matched by method only, so the
/// script replays against the client whatever paths, prompts and IDs a later run sends. The rules are
/// documented in README.md.
enum Capture {
    struct Invalid: Error, CustomStringConvertible {
        var description: String
    }

    /// The script for `captures`, one per start of the agent in the order given: a `steps` script for
    /// one capture, a `launches` script for several.
    static func script(from captures: [URL]) throws -> JSONValue {
        var launches: [Launch] = []
        for url in captures {
            let text = try String(contentsOf: url, encoding: .utf8)
            var launch = Launch()
            for (index, line) in text.split(separator: "\n").enumerated() {
                do {
                    try launch.add(try JSONValue(parsing: Data(line.utf8)))
                } catch {
                    throw Invalid(description: "\(url.lastPathComponent), line \(index + 1): \(error)")
                }
            }
            launches.append(launch)
        }
        guard let first = launches.first else {
            throw Invalid(description: "no captures to convert")
        }

        var script: [String: JSONValue] = ["description": .string(first.description)]
        if launches.count == 1 {
            script["steps"] = .array(first.steps)
        } else {
            script["launches"] = .array(launches.map { .array($0.steps) })
        }
        return .object(script)
    }

    /// One capture, turned into steps record by record.
    private struct Launch {
        var steps: [JSONValue] = []
        private var command: [String] = []
        private var started = ""
        private var agentInfo: JSONValue?
        /// The method of each client request not yet answered, by ID.
        private var unanswered: [JSONValue: String] = [:]
        /// The ID of the latest client request for each method: the only one a `respond` step can answer.
        private var latest: [String: JSONValue] = [:]
        private var clientClosed = false

        var description: String {
            var agent = "`\(command.joined(separator: " "))`"
            if case .string(let name)? = agentInfo?["name"] {
                let version: String = if case .string(let version)? = agentInfo?["version"] { " \(version)" } else { "" }
                agent = "\(name)\(version) (\(agent))"
            }
            return "Recorded from \(agent) on \(started) with FakeACPAgent --record. "
                + "The client's messages are matched by method only."
        }

        mutating func add(_ record: JSONValue) throws {
            guard case .object(let object) = record, object.count == 1, let (kind, body) = object.first else {
                throw Invalid(description: "a record is an object with exactly one key naming its kind")
            }
            switch kind {
            case "recording":
                if case .array(let command)? = body["command"] {
                    self.command = command.compactMap { if case .string(let part) = $0 { part } else { nil } }
                }
                if case .string(let started)? = body["started"] { self.started = started }
            case "client":
                try addClient(body)
            case "clientRaw":
                throw Invalid(description: "the client wrote a line that isn't JSON, which a script can't expect")
            case "agent":
                try addAgent(body)
            case "agentRaw":
                steps.append(["sendRaw": body])
            case "clientClosed":
                clientClosed = true
            case "agentExited":
                // An agent that exits once its input closes is what the fake agent does anyway.
                guard !clientClosed else { return }
                guard case .int(let status)? = body["status"] else {
                    throw Invalid(description: "agentExited needs an integer \"status\"")
                }
                steps.append(["exit": ["status": .int(status)]])
            default:
                throw Invalid(description: "unknown record kind \"\(kind)\"")
            }
        }

        private mutating func addClient(_ message: JSONValue) throws {
            switch (message["method"], message["id"]) {
            case (.string(let method)?, let id?):
                steps.append(["expectRequest": ["method": .string(method)]])
                unanswered[id] = method
                latest[method] = id
            case (.string(let method)?, nil):
                steps.append(["expectNotification": ["method": .string(method)]])
            case (nil, let id?):
                steps.append(["expectResponse": ["id": id]])
            default:
                throw Invalid(description: "the client wrote something that isn't JSON-RPC")
            }
        }

        private mutating func addAgent(_ message: JSONValue) throws {
            switch (message["method"], message["id"]) {
            case (.string(let method)?, let id?):
                var request: [String: JSONValue] = ["id": id, "method": .string(method)]
                request["params"] = message["params"]
                steps.append(["request": .object(request)])
            case (.string(let method)?, nil):
                var notification: [String: JSONValue] = ["method": .string(method)]
                notification["params"] = message["params"]
                steps.append(["notify": .object(notification)])
            case (nil, let id?):
                guard let method = unanswered.removeValue(forKey: id) else {
                    throw Invalid(description: "the agent answered \(id), which the client never asked or was already answered")
                }
                guard latest[method] == id else {
                    throw Invalid(description: "the agent answered an earlier \(method) after a later one, which a script can't replay")
                }
                if method == "initialize" { agentInfo = message["result"]?["agentInfo"] }
                var response: [String: JSONValue] = ["to": .string(method)]
                response["result"] = message["result"]
                response["error"] = message["error"]
                steps.append(["respond": .object(response)])
            default:
                let line = try message.serialized()
                steps.append(["sendRaw": .string(String(decoding: line, as: UTF8.self))])
            }
        }
    }
}
