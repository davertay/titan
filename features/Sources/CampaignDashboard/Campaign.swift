import Foundation

public struct Campaign: Equatable, Identifiable, Sendable {
  enum Stage: Equatable, Sendable {
    case designing(decisions: Int, fog: Fog, lastTalked: Date)
    case building(WorkflowProgress)
    case parked(WorkflowProgress, since: Date)
    case done(WorkflowProgress)
  }

  /// How much of the design is still unclear.
  enum Fog: Equatable, Sendable {
    case things(Int)
    case mostly
  }

  struct WorkflowProgress: Equatable, Sendable {
    var done = 0
    var running = 0
    var total = 0
  }

  public let id: UUID
  var emoji: String
  var title: String
  var repoNames: [String]
  var stage: Stage
}
