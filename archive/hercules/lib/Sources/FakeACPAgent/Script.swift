import ACP
import Foundation

/// A scripted exchange, read from the JSON file described in README.md.
struct Script {
    /// The steps each start of the agent plays, in order: one list for a script with `steps`, one per
    /// start for a script with `launches`.
    var launches: [[Step]]

    enum Step {
        case expectRequest(method: String, params: JSONValue?)
        case expectNotification(method: String, params: JSONValue?)
        case expectResponse(id: JSONValue, result: JSONValue?, error: JSONValue?)
        case respond(to: String, result: JSONValue?, error: JSONValue?)
        case notify(method: String, params: JSONValue?)
        case request(id: JSONValue, method: String, params: JSONValue?)
        case sendRaw(String)
        case exit(status: Int32, stderr: String?)
        case hang
    }

    struct Invalid: Error, CustomStringConvertible {
        var description: String
    }

    init(contentsOf url: URL) throws {
        let json = try JSONValue(parsing: Data(contentsOf: url))
        switch (json["steps"], json["launches"]) {
        case (.array(let steps)?, nil):
            launches = [try Self.steps(steps)]
        case (nil, .array(let launches)?) where !launches.isEmpty:
            self.launches = try launches.enumerated().map { index, launch in
                guard case .array(let steps) = launch else {
                    throw Invalid(description: "launch \(index + 1): a launch is an array of steps")
                }
                do {
                    return try Self.steps(steps)
                } catch let invalid as Invalid {
                    throw Invalid(description: "launch \(index + 1), \(invalid.description)")
                }
            }
        default:
            throw Invalid(description: "a script is an object with a \"steps\" array or a non-empty \"launches\" array")
        }
    }

    private static func steps(_ steps: [JSONValue]) throws -> [Step] {
        try steps.enumerated().map { index, step in
            do {
                return try Step(step)
            } catch let invalid as Invalid {
                throw Invalid(description: "step \(index + 1): \(invalid.description)")
            }
        }
    }
}

extension Script.Step {
    init(_ json: JSONValue) throws {
        guard case .object(let object) = json, object.count == 1, let (kind, body) = object.first else {
            throw Script.Invalid(description: "a step is an object with exactly one key naming its kind")
        }
        switch kind {
        case "expectRequest":
            self = .expectRequest(method: try body.string("method"), params: body["params"])
        case "expectNotification":
            self = .expectNotification(method: try body.string("method"), params: body["params"])
        case "expectResponse":
            self = .expectResponse(id: try body.required("id"), result: body["result"], error: body["error"])
        case "respond":
            guard (body["result"] == nil) != (body["error"] == nil) else {
                throw Script.Invalid(description: "respond needs exactly one of \"result\" or \"error\"")
            }
            self = .respond(to: try body.string("to"), result: body["result"], error: body["error"])
        case "notify":
            self = .notify(method: try body.string("method"), params: body["params"])
        case "request":
            self = .request(id: try body.required("id"), method: try body.string("method"), params: body["params"])
        case "sendRaw":
            guard case .string(let line) = body else {
                throw Script.Invalid(description: "sendRaw takes a string")
            }
            self = .sendRaw(line)
        case "exit":
            guard case .int(let status)? = body["status"] else {
                throw Script.Invalid(description: "exit needs an integer \"status\"")
            }
            let stderr: String? = if case .string(let text)? = body["stderr"] { text } else { nil }
            self = .exit(status: Int32(status), stderr: stderr)
        case "hang":
            self = .hang
        default:
            throw Script.Invalid(description: "unknown step kind \"\(kind)\"")
        }
    }

    /// How the step is named in diagnostics.
    var summary: String {
        switch self {
        case .expectRequest(let method, _): "expectRequest \(method)"
        case .expectNotification(let method, _): "expectNotification \(method)"
        case .expectResponse(let id, _, _): "expectResponse \(id)"
        case .respond(let method, _, _): "respond to \(method)"
        case .notify(let method, _): "notify \(method)"
        case .request(_, let method, _): "request \(method)"
        case .sendRaw: "sendRaw"
        case .exit(let status, _): "exit \(status)"
        case .hang: "hang"
        }
    }
}

private extension JSONValue {
    func required(_ key: String) throws -> JSONValue {
        guard let value = self[key] else {
            throw Script.Invalid(description: "missing \"\(key)\"")
        }
        return value
    }

    func string(_ key: String) throws -> String {
        guard case .string(let value) = try required(key) else {
            throw Script.Invalid(description: "\"\(key)\" must be a string")
        }
        return value
    }
}
