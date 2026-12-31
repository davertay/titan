import ClientProtocol
import Foundation

/// Answers the messages clients send.
struct ClientRequestHandler: Sendable {
  let status: any StatusReporting

  func reply(to text: String) -> ClientReply {
    let data = Data(text.utf8)
    let request: ClientRequest
    do {
      request = try JSONDecoder().decode(ClientRequest.self, from: data)
    } catch {
      let id = try? JSONDecoder().decode(Envelope.self, from: data).id
      return .error(.init(id: id, code: .invalid, message: "The message isn't a valid request."))
    }

    switch request {
    case .query(let query):
      switch query.query {
      case .status:
        return .reply(.init(id: query.id, result: .status(status.status())))
      case .unknown(let type):
        return .error(.init(id: query.id, code: .unsupported, message: "This daemon doesn't know the query \"\(type)\"."))
      }
    case .unknown(let type, let id):
      return .error(.init(id: id, code: .unsupported, message: "This daemon doesn't know the message type \"\(type)\"."))
    }
  }

  private struct Envelope: Decodable {
    var id: String
  }
}
