import ClientProtocol
import CustomDump
import Foundation
import JSONCoding
import Testing

@Suite
struct MessageTests {
  @Test(arguments: [
    (#"{"id":"q1","query":{"type":"status"},"type":"query"}"#, ClientRequest.query(.init(id: "q1", query: .status))),
    (#"{"id":"q1","query":{"type":"later"},"type":"query"}"#, .query(.init(id: "q1", query: .unknown(type: "later")))),
    (#"{"command":{"type":"startSession"},"id":"c1","type":"command"}"#, .command(.init(id: "c1", command: .startSession))),
    (
      #"{"command":{"sessionId":"s1","text":"hi","type":"sendPrompt"},"id":"c1","type":"command"}"#,
      .command(.init(id: "c1", command: .sendPrompt(.init(sessionID: "s1", text: "hi"))))
    ),
    (
      #"{"command":{"content":{"list":[1,null],"type":"x"},"type":"note.add"},"id":"c1","type":"command"}"#,
      .command(.init(id: "c1", command: .featureCommand(.init(name: "note.add", content: ["type": "x", "list": [1, nil]]))))
    ),
    (#"{"command":{"type":"later"},"id":"c1","type":"command"}"#, .command(.init(id: "c1", command: .featureCommand(.init(name: "later", content: nil))))),
    (#"{"id":"s1","type":"subscribe"}"#, .subscribe(.init(id: "s1", position: nil))),
    (
      #"{"id":"s1","position":{"logId":"a","sequence":7},"type":"subscribe"}"#,
      .subscribe(.init(id: "s1", position: LogPosition(logID: "a", sequence: 7)))
    ),
    (#"{"id":"s1","type":"unsubscribe"}"#, .unsubscribe(.init(id: "s1"))),
    (#"{"id":"c1","type":"later"}"#, .unknown(type: "later", id: "c1")),
    (#"{"type":"later"}"#, .unknown(type: "later", id: nil)),
  ])
  func request(json: String, request: ClientRequest) throws {
    expectNoDifference(try decode(json), request)
    expectNoDifference(try encode(request), json)
  }

  @Test(arguments: [
    (
      #"{"id":"q1","result":{"clients":2,"hosts":1,"pid":4312,"type":"status","uptime":192,"version":"0.1.0"},"type":"reply"}"#,
      ClientReply.reply(.init(id: "q1", result: .status(.init(version: "0.1.0", pid: 4312, uptime: 192, clients: 2, hosts: 1))))
    ),
    (#"{"id":"c1","result":{"sessionId":"s1","type":"sessionStarted"},"type":"reply"}"#, .reply(.init(id: "c1", result: .sessionStarted(.init(sessionID: "s1"))))),
    (#"{"id":"c1","result":{"type":"turnCompleted"},"type":"reply"}"#, .reply(.init(id: "c1", result: .turnCompleted))),
    (#"{"id":"c1","result":{"content":{"id":1},"type":"commandAccepted"},"type":"reply"}"#, .reply(.init(id: "c1", result: .commandAccepted(.init(result: ["id": 1], lastEvent: nil))))),
    (#"{"id":"c1","result":{"content":null,"type":"commandAccepted"},"type":"reply"}"#, .reply(.init(id: "c1", result: .commandAccepted(.init(result: nil, lastEvent: nil))))),
    (
      #"{"id":"c1","result":{"content":{"id":1},"lastEvent":7,"type":"commandAccepted"},"type":"reply"}"#,
      .reply(.init(id: "c1", result: .commandAccepted(.init(result: ["id": 1], lastEvent: 7))))
    ),
    (#"{"id":"c1","text":"hi","type":"update"}"#, .update(.init(id: "c1", text: "hi"))),
    (
      #"{"id":"s1","start":{"logId":"a","sequence":7},"type":"subscribed"}"#,
      .subscribed(.init(id: "s1", start: LogPosition(logID: "a", sequence: 7)))
    ),
    (
      #"{"event":{"name":"note.added","payload":"{\"b\":1, \"a\":1.0}","sequence":8},"id":"s1","type":"event"}"#,
      .event(.init(id: "s1", event: LoggedEvent(sequence: 8, name: "note.added", payload: #"{"b":1, "a":1.0}"#)))
    ),
    (#"{"id":"q1","result":{"type":"later"},"type":"reply"}"#, .reply(.init(id: "q1", result: .unknown(type: "later")))),
    (#"{"code":"unsupported","id":"q1","message":"No","type":"error"}"#, .error(.init(id: "q1", code: .unsupported, message: "No"))),
    (#"{"code":"later","message":"No","type":"error"}"#, .error(.init(id: nil, code: ErrorCode(rawValue: "later"), message: "No"))),
    (#"{"type":"later"}"#, .unknown(type: "later")),
  ])
  func reply(json: String, reply: ClientReply) throws {
    expectNoDifference(try decode(json), reply)
    expectNoDifference(try encode(reply), json)
  }

  @Test
  func ignoresExtraFields() throws {
    let json = #"{"type":"query","id":"q1","extra":1,"query":{"type":"status","extra":[]}}"#
    expectNoDifference(try decode(json), ClientRequest.query(.init(id: "q1", query: .status)))
  }

  private func decode<Message: Decodable>(_ json: String) throws -> Message {
    try JSONDecoder().decode(Message.self, from: Data(json.utf8))
  }

  private func encode(_ message: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(message), as: UTF8.self)
  }
}
