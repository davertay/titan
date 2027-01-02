import CryptoKit
import DaemonEvents
import Foundation
import JSONCoding
import SQLiteData

@Table("commandResults")
struct CommandRecord: Hashable, Sendable {
  @Column(primaryKey: true)
  let commandID: String
  var command: String
  var contentHash: String
  /// A `CommandOutcome` as JSON.
  var outcome: String
  /// The sequence number of the last event that the command appended, if any.
  var lastEvent: Int?
  var createdAt: Date

  /// Ignores the order of keys, because a client can encode a retry in a different order.
  static func hash(of content: JSONValue) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return SHA256.hash(data: try encoder.encode(content)).map { String(format: "%02x", $0) }.joined()
  }
}

enum CommandOutcome<Result: Codable & Sendable>: Codable, Sendable {
  case result(Result)
  case refusal(CommandRefusal)

  private enum CodingKeys: String, CodingKey {
    case result
    case refusal
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    if container.contains(.refusal) {
      self = .refusal(try container.decode(CommandRefusal.self, forKey: .refusal))
    } else {
      self = .result(try container.decode(Result.self, forKey: .result))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .result(let result): try container.encode(result, forKey: .result)
    case .refusal(let refusal): try container.encode(refusal, forKey: .refusal)
    }
  }
}
