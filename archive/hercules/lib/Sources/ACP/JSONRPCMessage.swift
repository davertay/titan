import Foundation

/// A JSON-RPC 2.0 request ID. The client numbers its own requests; an agent may use either form.
public enum JSONRPCID: Hashable, Sendable, CustomStringConvertible {
    case number(Int)
    case string(String)

    init?(_ json: JSONValue) {
        switch json {
        case .int(let value): self = .number(value)
        case .string(let value): self = .string(value)
        default: return nil
        }
    }

    var json: JSONValue {
        switch self {
        case .number(let value): .int(value)
        case .string(let value): .string(value)
        }
    }

    public var description: String {
        switch self {
        case .number(let value): String(value)
        case .string(let value): value
        }
    }
}

/// A request from the agent to the client, such as `session/request_permission`.
public struct JSONRPCRequest: Hashable, Sendable {
    public var id: JSONRPCID
    public var method: String
    public var params: JSONValue?

    public init(id: JSONRPCID, method: String, params: JSONValue? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

/// A notification from the agent, such as `session/update`.
public struct JSONRPCNotification: Hashable, Sendable {
    public var method: String
    public var params: JSONValue?

    public init(method: String, params: JSONValue? = nil) {
        self.method = method
        self.params = params
    }
}

/// A JSON-RPC error object: what an agent answers a failed request with, and what a client request
/// handler throws to answer the agent with an error.
public struct JSONRPCError: Error, Codable, Hashable, Sendable {
    public var code: ErrorCode
    public var message: String
    public var data: JSONValue?

    public init(code: ErrorCode, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static func methodNotFound(_ method: String) -> JSONRPCError {
        JSONRPCError(code: .methodNotFound, message: "Method not found: \(method)")
    }
}

/// One line of the wire, in either direction.
enum JSONRPCMessage: Sendable {
    case request(JSONRPCRequest)
    case notification(JSONRPCNotification)
    case response(id: JSONRPCID, result: Result<JSONValue, JSONRPCError>)

    /// Parses one newline-delimited message; `nil` when the line isn't a JSON-RPC 2.0 message.
    init?(line: Data) {
        guard
            let value = try? JSONValue(parsing: line),
            case .object(let object) = value,
            object["jsonrpc"] == .string("2.0")
        else { return nil }
        let id = object["id"].flatMap(JSONRPCID.init)

        if case .string(let method)? = object["method"] {
            if object["id"] == nil {
                self = .notification(JSONRPCNotification(method: method, params: object["params"]))
            } else if let id {
                self = .request(JSONRPCRequest(id: id, method: method, params: object["params"]))
            } else {
                return nil
            }
        } else if let id, let result = object["result"] {
            self = .response(id: id, result: .success(result))
        } else if let id, let error = try? object["error"]?.decode(as: JSONRPCError.self) {
            self = .response(id: id, result: .failure(error))
        } else {
            return nil
        }
    }

    /// The message as one newline-terminated line.
    func line() throws -> Data {
        var object: [String: JSONValue] = ["jsonrpc": "2.0"]
        switch self {
        case .request(let request):
            object["id"] = request.id.json
            object["method"] = .string(request.method)
            object["params"] = request.params
        case .notification(let notification):
            object["method"] = .string(notification.method)
            object["params"] = notification.params
        case .response(let id, .success(let result)):
            object["id"] = id.json
            object["result"] = result
        case .response(let id, .failure(let error)):
            object["id"] = id.json
            object["error"] = try JSONValue(encoding: error)
        }
        return try JSONValue.object(object).serialized() + Data("\n".utf8)
    }
}
