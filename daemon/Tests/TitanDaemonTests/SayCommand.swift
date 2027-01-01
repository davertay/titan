import ClientProtocol
import DaemonEvents
import SQLiteData
import Synchronization

@testable import DaemonStore

struct Said: DaemonEvent {
  static let name = "test.said"
  var text: String

  func apply(to db: Database) throws {}
}

struct Say: DaemonCommand {
  static let name = "test.say"
  var text: String
  var refuses: Bool?

  struct Result: Codable, Hashable {
    /// How often the handler has run, so that a second run gives a different result.
    var runs: Int
  }
}

struct SayHandler: CommandHandler {
  let runs = RunCounter()
  var onHandle: @Sendable (_ runs: Int) throws -> Void = { _ in }
  var onCommit: @Sendable () -> Void = {}

  func handle(_ command: Say, in transaction: EventTransaction) throws -> Say.Result {
    let count = runs.increment()
    try transaction.append(Said(text: command.text))
    transaction.afterCommit(onCommit)
    try onHandle(count)
    if command.refuses == true { throw CommandRefusal(code: ErrorCode(rawValue: "tooLoud"), message: "Not so loud.") }
    return Say.Result(runs: count)
  }
}

final class RunCounter: Sendable {
  private let value = Mutex(0)
  var count: Int { value.withLock { $0 } }

  func increment() -> Int {
    value.withLock {
      $0 += 1
      return $0
    }
  }
}
