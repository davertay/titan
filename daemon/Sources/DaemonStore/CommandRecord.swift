import DaemonEvents
import Foundation
import SQLiteData

/// The saved outcome of a command, kept to answer a retry.
@Table("commandResults")
struct CommandRecord: Hashable, Sendable {
  @Column(primaryKey: true)
  let commandID: String
  var command: String
  /// A `CommandOutcome` as JSON.
  var outcome: String
  var createdAt: Date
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
