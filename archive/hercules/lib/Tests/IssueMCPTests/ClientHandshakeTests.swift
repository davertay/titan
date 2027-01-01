import Foundation
import MCP
import SQLiteData
import Store
import Testing

@testable import IssueMCP

/// Each MCP client an agent adapter uses opens with its own `initialize`, and a server that can't decode
/// one never starts: the agent runs without Hercules's tools and nothing says so.
@Suite("MCP client handshakes")
struct ClientHandshakeTests {
    /// Codex's MCP client, as recorded from codex-acp 1.13.1. Its `experimental` capability has an object
    /// value, which swift-sdk 0.12.1 couldn't decode.
    private static let codexInitialize = #"""
        {"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"experimental":{"codex/auth-change":{}},"elicitation":{"form":{},"url":{}}},"clientInfo":{"name":"codex-mcp-client","title":"Codex","version":"0.156.1"}}}
        """#

    @Test func theToolsServerAcceptsCodexsInitialize() async throws {
        let database = try openWorkflowDatabase(at: Self.temporaryDirectory())
        let server = await makeHerculesMCPServer(
            workflowID: UUID(), sessionID: UUID(), database: database,
            channelDirectory: Self.temporaryDirectory()
        )
        let response = try await Self.initialize(server, with: Self.codexInitialize)
        #expect(response["error"] == nil)
        #expect((response["result"] as? [String: Any])?["serverInfo"] != nil)
    }

    /// Sends `request` to `server` as raw JSON, the way a client that isn't the SDK's own writes it, and
    /// returns the server's answer.
    private static func initialize(_ server: Server, with request: String) async throws -> [String: Any] {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        try await server.start(transport: serverTransport)
        defer { Task { await server.stop() } }
        try await clientTransport.connect()
        try await clientTransport.send(Data(request.utf8))
        for try await data in await clientTransport.receive() {
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        Issue.record("The server closed the connection without answering initialize")
        return [:]
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ClientHandshakeTests-\(UUID().uuidString)", isDirectory: true)
    }
}
