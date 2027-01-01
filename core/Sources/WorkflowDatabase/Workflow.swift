import Foundation
import SQLiteData

@Table
public struct Workflow: Equatable, Identifiable, Sendable {
  public let id: UUID
  /// The short number shown to users, unique across all repos.
  public let number: Int
  public var emoji: String
  public var title: String
  public var repoID: Repo.ID
  public var kind: Kind?
  public var status: Status
  public var phase: Phase
  /// Free text describing what is happening.
  public var nowLine: String
  public var issueProgress: IssueProgress?
  public var linesChanged: LinesChanged?
  /// In US dollars.
  public var spend: Double
  public var turns: Int
  public var host: String
  public var agentSeconds: Int?
  public var pullRequest: PullRequest?
  public var updatedAt: Date

  public init(
    id: UUID,
    number: Int,
    emoji: String,
    title: String,
    repoID: Repo.ID,
    kind: Kind? = nil,
    status: Status,
    phase: Phase,
    nowLine: String,
    issueProgress: IssueProgress? = nil,
    linesChanged: LinesChanged? = nil,
    spend: Double,
    turns: Int,
    host: String,
    agentSeconds: Int? = nil,
    pullRequest: PullRequest? = nil,
    updatedAt: Date
  ) {
    self.id = id
    self.number = number
    self.emoji = emoji
    self.title = title
    self.repoID = repoID
    self.kind = kind
    self.status = status
    self.phase = phase
    self.nowLine = nowLine
    self.issueProgress = issueProgress
    self.linesChanged = linesChanged
    self.spend = spend
    self.turns = turns
    self.host = host
    self.agentSeconds = agentSeconds
    self.pullRequest = pullRequest
    self.updatedAt = updatedAt
  }
}

extension Workflow {
  public enum Kind: String, CaseIterable, Codable, QueryBindable, Sendable {
    case bug = "bug"
    case feature = "feature"
    case prototype = "prototype"
    case investigation = "investigation"
  }

  /// The steps a workflow moves through, in order.
  public enum Phase: String, CaseIterable, QueryBindable, Sendable {
    case design = "design"
    case allocate = "allocate"
    case execute = "execute"
    case review = "review"
    case `try` = "try"
    case pr = "pr"
  }

  @Selection
  public struct IssueProgress: Equatable, Sendable {
    @Column("issuesCompleted")
    public var completed: Int
    @Column("issuesTotal")
    public var total: Int

    public init(completed: Int, total: Int) {
      self.completed = completed
      self.total = total
    }
  }

  @Selection
  public struct LinesChanged: Equatable, Sendable {
    @Column("linesAdded")
    public var added: Int
    @Column("linesRemoved")
    public var removed: Int

    public init(added: Int, removed: Int) {
      self.added = added
      self.removed = removed
    }
  }

  @Selection
  public struct PullRequest: Equatable, Sendable {
    @Column("pullRequestNumber")
    public var number: Int
    @Column("pullRequestChecks")
    public var checks: Checks

    public init(number: Int, checks: Checks) {
      self.number = number
      self.checks = checks
    }

    public enum Checks: String, CaseIterable, QueryBindable, Sendable {
      case passed = "passed"
      case failing = "failing"
      case running = "running"
    }
  }
}
