import ACP
import Foundation
import Testing

/// How the generated ACP types meet the wire: tagged unions, unknown values, and the schema's
/// tolerant-decoding hints.
@Suite("Generated ACP types")
struct GeneratedTypesTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONValue(parsing: Data(json.utf8)).decode(as: type)
    }

    @Test func aTaggedUnionRoundTripsWithItsTag() throws {
        let json: JSONValue = [
            "sessionUpdate": "agent_message_chunk",
            "content": ["type": "text", "text": "Hello"],
            "messageId": "message-1",
        ]
        let update = try json.decode(as: SessionUpdate.self)

        #expect(update == .agentMessageChunk(ContentChunk(content: .text(TextContent(text: "Hello")), messageId: "message-1")))
        #expect(try JSONValue(encoding: update) == json)
    }

    @Test func anUnknownVariantIsKeptAsRawJSON() throws {
        let json: JSONValue = ["sessionUpdate": "hologram", "depth": 3]
        let update = try json.decode(as: SessionUpdate.self)

        #expect(update == .unknown(json))
        #expect(try JSONValue(encoding: update) == json)
    }

    @Test func anUnknownStringValueIsKept() throws {
        let response = try decode(PromptResponse.self, #"{"stopReason": "paused"}"#)

        #expect(response.stopReason == .unknown("paused"))
        #expect(response.stopReason.rawValue == "paused")
        #expect(try decode(PromptResponse.self, #"{"stopReason": "cancelled"}"#).stopReason == .cancelled)
    }

    @Test func anUntaggedVariantIsTheDefault() throws {
        let server = try decode(McpServer.self, #"{"name": "hercules", "command": "/bin/hercules", "args": [], "env": []}"#)

        #expect(server == .stdio(McpServerStdio(name: "hercules", command: "/bin/hercules", args: [], env: [])))
        #expect(try JSONValue(encoding: server)["type"] == nil)
    }

    @Test func sharedPropertiesAndTheVariantShareOneObject() throws {
        let json: JSONValue = [
            "sessionId": "session-1",
            "configId": "fast",
            "type": "boolean",
            "value": true,
        ]
        let request = try json.decode(as: SetSessionConfigOptionRequest.self)

        #expect(request.configId == "fast")
        #expect(request.variant == .boolean(.init(value: true)))
        #expect(try JSONValue(encoding: request) == json)
    }

    @Test func aBadOptionalFieldDecodesAsItsDefault() throws {
        let capabilities = try decode(AgentCapabilities.self, #"{"loadSession": "yes", "promptCapabilities": 4}"#)

        #expect(capabilities.loadSession == false)
        #expect(capabilities.promptCapabilities == nil)
    }

    @Test func badListItemsAreDropped() throws {
        let update = try decode(ToolCallUpdate.self, """
            {"toolCallId": "call-1", "content": [
                {"type": "content", "content": {"type": "text", "text": "kept"}},
                {"type": "diff"}
            ]}
            """)

        #expect(update.content == [.content(Content(content: .text(TextContent(text: "kept"))))])
    }

    @Test func aMissingRequiredFieldStillFails() throws {
        #expect(throws: DecodingError.self) {
            try decode(PromptResponse.self, "{}")
        }
    }
}
