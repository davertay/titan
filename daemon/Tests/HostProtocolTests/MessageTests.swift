import CustomDump
import Foundation
import HostProtocol
import JSONCoding
import Testing

@Suite
struct MessageTests {
  @Test
  func constants() {
    #expect(HostProtocolConstants.protocolVersion == 1)
    #expect(HostProtocolConstants.unsupportedVersionCloseCode == 4001)
    #expect(HostProtocolConstants.maxHostMessageBytes == 65_536)
    #expect(HostProtocolConstants.heartbeatIntervalSeconds == 15)
    #expect(HostProtocolConstants.reconnectLimitMinutes == 5)
  }

  @Test(arguments: Example.Direction.allCases)
  func unknownMessageKeepsJSON(direction: Example.Direction) throws {
    let data = try Example.data(.unknown, direction, "message")
    let raw = try JSONValue(parsing: data)
    switch direction {
    case .daemonToHost: expectNoDifference(try decode(data), DaemonMessage.unknown(raw))
    case .hostToDaemon: expectNoDifference(try decode(data), HostMessage.unknown(raw))
    }
  }

  @Test
  func unknownCommandExposesID() throws {
    let message: DaemonMessage = try decode(Example.data(.unknown, .daemonToHost, "command"))
    guard case .command(let command) = message, case .unknown(.object(let raw)) = command.command else {
      Issue.record("Unexpected message: \(message)")
      return
    }
    #expect(command.id == "c9")
    #expect(raw["type"] == "steer")
  }

  @Test
  func unknownEventExposesSeqAndCommandID() throws {
    let message: HostMessage = try decode(Example.data(.unknown, .hostToDaemon, "event"))
    guard case .event(let event) = message, case .unknown(.object(let raw)) = event.event else {
      Issue.record("Unexpected message: \(message)")
      return
    }
    #expect(event.seq == 7)
    #expect(event.commandId == "c9")
    #expect(raw["type"] == "toolCall")
  }

  @Test
  func unknownEnumValuesKeepRawValue() throws {
    expectNoDifference(
      try decode(Example.data(.unknown, .hostToDaemon, "event-turn-end-reason")),
      HostMessage.event(.init(seq: 8, commandId: "c9", event: .turnEnd(.init(reason: .unknown("cancelled")))))
    )
    expectNoDifference(
      try decode(Example.data(.unknown, .hostToDaemon, "event-error-code")),
      HostMessage.event(.init(seq: 9, commandId: "c9", event: .error(.init(code: .unknown("rateLimited"), message: "Try again later"))))
    )
  }

  @Test
  func ignoresExtraFieldsOnKnownTypes() throws {
    let command = #"{"type":"command","id":"c1","extra":1,"command":{"type":"startSession","extra":{"a":null}}}"#
    expectNoDifference(try decode(Data(command.utf8)), DaemonMessage.command(.init(id: "c1", command: .startSession)))

    let event = #"{"type":"event","seq":1,"commandId":"c1","extra":[],"event":{"type":"textDelta","text":"hi","extra":true}}"#
    expectNoDifference(
      try decode(Data(event.utf8)),
      HostMessage.event(.init(seq: 1, commandId: "c1", event: .textDelta(.init(text: "hi"))))
    )
  }

  private func decode<Message: Decodable>(_ data: Data) throws -> Message {
    try JSONDecoder().decode(Message.self, from: data)
  }
}
