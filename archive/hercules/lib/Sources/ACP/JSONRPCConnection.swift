import Foundation

/// Why a connection stopped. Every request still outstanding fails with it, and so does every request
/// made afterwards.
public enum JSONRPCConnectionError: Error, Equatable, Sendable {
    /// The agent wrote a line that isn't a JSON-RPC 2.0 message. The line is kept for diagnosis.
    case malformedMessage(String)
    /// The agent closed its output: it exited, crashed or was killed.
    case agentExited
    /// The client closed the connection.
    case closed
}

/// The client side of a JSON-RPC 2.0 conversation with an agent: numbers outgoing requests and pairs
/// each response with its caller, and hands the agent's notifications and requests to caller-supplied
/// handlers.
///
/// It knows nothing about processes or pipes. A transport feeds it incoming lines, drains `outgoing`,
/// and reports the end of input; ``AgentProcess`` is the stdio one.
public actor JSONRPCConnection {
    /// Answers a request from the agent. Throw a ``JSONRPCError`` to answer with that error; any other
    /// error is answered as an internal error.
    public typealias RequestHandler = @Sendable (JSONRPCRequest) async throws -> JSONValue
    /// Sees each of the agent's notifications as it arrives, before any later message is handled — so
    /// by the time a request returns, every notification the agent sent ahead of its response has been
    /// through the handler. It is the only way to observe notifications: the connection keeps none, so
    /// a notification is gone once the handler returns.
    public typealias NotificationHandler = @Sendable (JSONRPCNotification) -> Void

    /// Newline-terminated messages for the transport to write, in order. Finishes when the connection
    /// stops, which is the transport's cue to close the agent's input.
    nonisolated let outgoing: AsyncStream<Data>

    private let outgoingSink: AsyncStream<Data>.Continuation
    private let handleRequest: RequestHandler
    private let handleNotification: NotificationHandler
    private var nextRequestID = 0
    private var pending: [JSONRPCID: CheckedContinuation<JSONValue, any Error>] = [:]
    private var nextHandlerKey = 0
    private var handlers: [Int: Task<Void, Never>] = [:]
    private var failure: JSONRPCConnectionError?

    init(requestHandler: @escaping RequestHandler, notificationHandler: @escaping NotificationHandler = { _ in }) {
        (outgoing, outgoingSink) = AsyncStream.makeStream()
        handleRequest = requestHandler
        handleNotification = notificationHandler
    }

    /// Sends a request and waits for its result. Throws the agent's ``JSONRPCError``, a
    /// ``JSONRPCConnectionError`` when the connection stops first, or `CancellationError` when the
    /// calling task is cancelled — a late response to a cancelled request is dropped.
    public func request(_ method: String, params: JSONValue? = nil) async throws -> JSONValue {
        try await send(request: method, params: params)
    }

    /// Sends a notification. Throws the ``JSONRPCConnectionError`` once the connection has stopped.
    public func notify(_ method: String, params: JSONValue? = nil) throws {
        try send(notification: method, params: params)
    }

    // The typed overloads funnel into these rather than the methods above: a `JSONValue` is itself
    // `Encodable`, so calling `notify(_:params:)` from them would pick the generic overload again.

    private func send(request method: String, params: JSONValue?) async throws -> JSONValue {
        let id = JSONRPCID.number(nextRequestID)
        nextRequestID += 1
        let line = try JSONRPCMessage.request(JSONRPCRequest(id: id, method: method, params: params)).line()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if let failure {
                    continuation.resume(throwing: failure)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    pending[id] = continuation
                    outgoingSink.yield(line)
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    private func send(notification method: String, params: JSONValue?) throws {
        if let failure { throw failure }
        outgoingSink.yield(try JSONRPCMessage.notification(JSONRPCNotification(method: method, params: params)).line())
    }

    // MARK: Transport side

    /// Handles one line the agent wrote. A line that isn't a JSON-RPC message stops the connection.
    func receive(_ line: Data) {
        guard failure == nil else { return }
        guard let message = JSONRPCMessage(line: line) else {
            stop(.malformedMessage(String(decoding: line, as: UTF8.self)))
            return
        }
        switch message {
        case .response(let id, let result):
            // No match means the caller abandoned the request; its late answer is dropped.
            pending.removeValue(forKey: id)?.resume(with: result.mapError { $0 })
        case .notification(let notification):
            handleNotification(notification)
        case .request(let request):
            answer(request)
        }
    }

    /// The agent's output has ended.
    func receiveEndOfInput() {
        stop(.agentExited)
    }

    /// Stops the connection from the client side. Harmless once already stopped.
    func close() {
        stop(.closed)
    }

    // MARK: Private

    private func answer(_ request: JSONRPCRequest) {
        let key = nextHandlerKey
        nextHandlerKey += 1
        handlers[key] = Task { [handleRequest, outgoingSink] in
            let result: Result<JSONValue, JSONRPCError>
            do {
                result = .success(try await handleRequest(request))
            } catch let error as JSONRPCError {
                result = .failure(error)
            } catch {
                result = .failure(JSONRPCError(code: .internalError, message: String(describing: error)))
            }
            // Yielding after the connection stopped is a no-op: the stream has finished.
            if let line = try? JSONRPCMessage.response(id: request.id, result: result).line() {
                outgoingSink.yield(line)
            }
            self.handlerFinished(key)
        }
    }

    private func handlerFinished(_ key: Int) {
        handlers[key] = nil
    }

    private func abandon(_ id: JSONRPCID) {
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func stop(_ reason: JSONRPCConnectionError) {
        guard failure == nil else { return }
        failure = reason
        for continuation in pending.values {
            continuation.resume(throwing: reason)
        }
        pending = [:]
        for handler in handlers.values {
            handler.cancel()
        }
        handlers = [:]
        outgoingSink.finish()
    }
}

extension JSONRPCConnection {
    /// Sends a request with typed parameters and decodes its result — typically generated ACP types.
    public func request<Response: Decodable>(
        _ method: String,
        params: some Encodable & Sendable,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        try await send(request: method, params: JSONValue(encoding: params)).decode(as: type)
    }

    /// Sends a notification with typed parameters.
    public func notify(_ method: String, params: some Encodable & Sendable) throws {
        try send(notification: method, params: JSONValue(encoding: params))
    }

    /// The default ``RequestHandler``: answers every agent request with "method not found".
    public static let rejectingRequests: RequestHandler = { request in
        throw JSONRPCError.methodNotFound(request.method)
    }
}
