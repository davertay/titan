import ACP
import Foundation
import Synchronization
import Testing

/// The JSON-RPC layer against the fake agent over real stdio. Each test replays a script from
/// `Scripts/`; the script format is documented in `Sources/FakeACPAgent/README.md`.
@Suite("JSON-RPC connection — fake agent over stdio", .timeLimit(.minutes(1)))
struct JSONRPCConnectionTests {
    /// The fake agent is built with the test bundle, since the test target depends on it.
    private static let executable: URL = {
        // Beside the test bundle's resources under the native build system; Swift Build nests the
        // resources inside the `.xctest` bundle, a few levels below the products directory.
        let beside = Bundle.module.bundleURL.deletingLastPathComponent()
        var directory = beside
        for _ in 0..<5 {
            let candidate = directory.appending(path: "FakeACPAgent")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        return beside.appending(path: "FakeACPAgent")
    }()

    private func agent(_ script: String, shutdownGrace: Duration = .seconds(2)) throws -> AgentProcess {
        let scriptURL = try #require(Bundle.module.url(forResource: script, withExtension: "json", subdirectory: "Scripts"))
        let executable = Self.executable
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "FakeACPAgent not built at \(executable.path)")
        return AgentProcess(executable: executable, arguments: ["--script", scriptURL.path], shutdownGrace: shutdownGrace)
    }

    /// A notification handler that passes each notification on to a stream the test can wait on.
    private func streamingNotifications() -> (AsyncStream<JSONRPCNotification>, JSONRPCConnection.NotificationHandler) {
        let (notifications, sink) = AsyncStream<JSONRPCNotification>.makeStream()
        return (notifications, { notification in sink.yield(notification) })
    }

    // MARK: Requests and responses

    @Test func typedRequestsDecodeTheAgentsResponse() async throws {
        try await agent("initialize").withConnection { connection in
            let response = try await connection.request(
                ACPMethod.Agent.initialize,
                params: InitializeRequest(protocolVersion: ACPSchema.protocolVersion),
                as: InitializeResponse.self
            )
            #expect(response.protocolVersion == 1)
            #expect(response.agentCapabilities?.loadSession == true)
            #expect(response.agentCapabilities?.sessionCapabilities?.resume != nil)
            #expect(response.agentInfo?.name == "fake-agent")

            let refusal = await #expect(throws: JSONRPCError.self) {
                try await connection.request(
                    ACPMethod.Agent.sessionNew,
                    params: NewSessionRequest(cwd: "/tmp/worktree", mcpServers: []),
                    as: NewSessionResponse.self
                )
            }
            #expect(refusal?.code == .authenticationRequired)
            #expect(refusal?.message == "Authentication required")
        }
    }

    @Test func responsesReachTheRequestTheyAnswer() async throws {
        let (stream, handler) = streamingNotifications()
        try await agent("correlation").withConnection(handlingNotifications: handler) { connection in
            var notifications = stream.makeAsyncIterator()
            async let first = connection.request("test/first")
            // Waiting for the agent to confirm the first request fixes the order they are sent in.
            #expect(await notifications.next()?.method == "test/received")
            async let second = connection.request("test/second")

            let (firstAnswer, secondAnswer) = try await (first, second)
            #expect(firstAnswer == ["answer": "first"])
            #expect(secondAnswer == ["answer": "second"])
        }
    }

    // MARK: Notifications

    @Test func notificationsFlowBothWaysInOrder() async throws {
        let (notifications, handler) = streamingNotifications()
        let updates = try await agent("notifications").withConnection(handlingNotifications: handler) { connection in
            try await connection.notify("test/ping", params: ["n": 1])
            var updates: [SessionNotification] = []
            for await notification in notifications.prefix(2) {
                #expect(notification.method == ACPMethod.Client.sessionUpdate)
                updates.append(try #require(notification.params).decode(as: SessionNotification.self))
            }
            return updates
        }

        #expect(updates.map(\.sessionId) == ["session-1", "session-1"])
        guard
            updates.count == 2,
            case .agentThoughtChunk(let thought) = updates[0].update,
            case .agentMessageChunk(let message) = updates[1].update
        else {
            Issue.record("Expected a thought chunk then a message chunk, got \(updates)")
            return
        }
        #expect(thought.content == .text(TextContent(text: "Thinking")))
        #expect(message.content == .text(TextContent(text: "Hello")))
    }

    @Test func theNotificationHandlerHasSeenEveryUpdateByTheTimeTheRequestReturns() async throws {
        let seen = SynchronousRecorder()
        let handler: JSONRPCConnection.NotificationHandler = { notification in
            seen.record(notification.method)
        }
        let seenWhenAnswered = try await agent("notifications-before-response")
            .withConnection(handlingNotifications: handler) { connection in
                _ = try await connection.request(
                    ACPMethod.Agent.sessionPrompt,
                    params: PromptRequest(sessionId: "session-1", prompt: [.text(TextContent(text: "Hi"))]),
                    as: PromptResponse.self
                )
                return seen.methods
            }

        #expect(seenWhenAnswered == [ACPMethod.Client.sessionUpdate, ACPMethod.Client.sessionUpdate])
    }

    // MARK: Requests from the agent

    @Test func theAgentsRequestsAreAnsweredByTheClientHandler() async throws {
        let handled = Recorder()
        let handler: JSONRPCConnection.RequestHandler = { request in
            await handled.record(request.method)
            guard request.method == ACPMethod.Client.sessionRequestPermission else {
                throw JSONRPCError.methodNotFound(request.method)
            }
            let permission = try #require(request.params).decode(as: RequestPermissionRequest.self)
            let allow = try #require(permission.options.first { $0.kind == .allowOnce })
            return try JSONValue(encoding: RequestPermissionResponse(
                outcome: .selected(SelectedPermissionOutcome(optionId: allow.optionId))
            ))
        }

        // The agent answers the prompt only once both of the client's answers matched its script.
        let response = try await agent("permission").withConnection(handlingRequests: handler) { connection in
            try await connection.request(
                ACPMethod.Agent.sessionPrompt,
                params: PromptRequest(sessionId: "session-1", prompt: [.text(TextContent(text: "Edit the README"))]),
                as: PromptResponse.self
            )
        }

        #expect(response.stopReason == .endTurn)
        #expect(await handled.methods == [ACPMethod.Client.sessionRequestPermission, ACPMethod.Client.fsReadTextFile])
    }

    // MARK: Failures surface as errors

    @Test(arguments: [
        ("not-json", "this is not json"),
        ("not-json-rpc", #"{"id":0,"result":{}}"#),
    ])
    func malformedOutputFailsTheConnection(script: String, line: String) async throws {
        try await agent(script, shutdownGrace: .milliseconds(200)).withConnection { connection in
            await #expect(throws: JSONRPCConnectionError.malformedMessage(line)) {
                try await connection.request(ACPMethod.Agent.initialize)
            }
            await #expect(throws: JSONRPCConnectionError.malformedMessage(line)) {
                try await connection.request(ACPMethod.Agent.initialize)
            }
        }
    }

    @Test func anAgentExitingEarlyFailsTheOutstandingRequest() async throws {
        try await agent("crash").withConnection { connection in
            await #expect(throws: JSONRPCConnectionError.agentExited) {
                try await connection.request(ACPMethod.Agent.initialize)
            }
            await #expect(throws: JSONRPCConnectionError.agentExited) {
                try await connection.notify("test/after-exit")
            }
        }
    }

    @Test func theAgentsStderrIsKeptAsATail() async throws {
        let stderr = StderrTail()
        _ = try await agent("crash").withConnection(stderr: stderr) { connection in
            await #expect(throws: JSONRPCConnectionError.agentExited) {
                try await connection.request(ACPMethod.Agent.initialize)
            }
        }
        #expect(stderr.text == "fake agent crashed\n")
    }

    @Test func aScriptMismatchEndsTheAgent() async throws {
        _ = try await agent("initialize").withConnection { connection in
            await #expect(throws: JSONRPCConnectionError.agentExited) {
                try await connection.request("not/in/the/script")
            }
        }
    }

    @Test func aHungAgentCanBeAbandonedAndIsKilledOnShutdown() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        try await agent("hang", shutdownGrace: .milliseconds(200)).withConnection { connection in
            let prompt = Task { try await connection.request(ACPMethod.Agent.sessionPrompt) }
            try await Task.sleep(for: .milliseconds(200))
            prompt.cancel()
            await #expect(throws: CancellationError.self) { try await prompt.value }
        }
        // The hung agent ignores its input closing, so shutdown has to escalate to a signal.
        #expect(clock.now - start < .seconds(10))
    }

    @Test func anAgentIgnoringCancelLeavesThePromptPendingUntilClose() async throws {
        let (stream, handler) = streamingNotifications()
        let prompt = try await agent("ignore-cancel").withConnection(handlingNotifications: handler) { connection in
            var notifications = stream.makeAsyncIterator()
            let prompt = Task {
                try await connection.request(
                    ACPMethod.Agent.sessionPrompt,
                    params: PromptRequest(sessionId: "session-1", prompt: [.text(TextContent(text: "Go"))]),
                    as: PromptResponse.self
                )
            }
            #expect(await notifications.next()?.method == ACPMethod.Client.sessionUpdate)
            try await connection.notify(ACPMethod.Agent.sessionCancel, params: CancelNotification(sessionId: "session-1"))
            // The agent carries on after the cancel instead of ending the Turn.
            let update = try #require(await notifications.next()?.params).decode(as: SessionNotification.self)
            #expect(update.update == .agentMessageChunk(ContentChunk(content: .text(TextContent(text: "Still working")))))
            return prompt
        }

        await #expect(throws: JSONRPCConnectionError.closed) { try await prompt.value }
    }
}

private actor Recorder {
    private(set) var methods: [String] = []

    func record(_ method: String) {
        methods.append(method)
    }
}

/// Records from synchronous code, such as a notification handler.
private final class SynchronousRecorder: Sendable {
    private let storage = Mutex<[String]>([])

    func record(_ method: String) {
        storage.withLock { $0.append(method) }
    }

    var methods: [String] {
        storage.withLock { $0 }
    }
}
