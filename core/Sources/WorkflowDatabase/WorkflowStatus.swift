import SQLiteData

extension Workflow {
  /// The dashboard section a workflow belongs to. Chosen by whoever writes the row, never derived.
  public enum Status: Equatable, Sendable {
    case needsYou(AttentionReason)
    case running
    case inReview
    case done
    case parked
  }

  public enum AttentionReason: String, CaseIterable, QueryBindable, Sendable {
    case question = "question"
    case flaggedReview = "flaggedReview"
    case parkedDiscovery = "parkedDiscovery"
    case fault = "fault"
    case readyToTry = "readyToTry"
  }
}

extension Workflow.Status {
  /// A status without its attention reason, as stored in the `status` column.
  public enum Name: String, CaseIterable, QueryBindable, Sendable {
    case needsYou = "needsYou"
    case running = "running"
    case inReview = "inReview"
    case done = "done"
    case parked = "parked"
  }

  public var name: Name {
    switch self {
    case .needsYou: .needsYou
    case .running: .running
    case .inReview: .inReview
    case .done: .done
    case .parked: .parked
    }
  }

  public var attentionReason: Workflow.AttentionReason? {
    switch self {
    case .needsYou(let reason): reason
    case .running, .inReview, .done, .parked: nil
    }
  }

  init(name: Name, attentionReason: Workflow.AttentionReason?) throws {
    switch (name, attentionReason) {
    case (.needsYou, let reason?): self = .needsYou(reason)
    case (.running, nil): self = .running
    case (.inReview, nil): self = .inReview
    case (.done, nil): self = .done
    case (.parked, nil): self = .parked
    case (.needsYou, nil), (.running, _?), (.inReview, _?), (.done, _?), (.parked, _?):
      throw InvalidStatus(name: name, attentionReason: attentionReason)
    }
  }
}

struct InvalidStatus: Error, Equatable {
  let name: Workflow.Status.Name
  let attentionReason: Workflow.AttentionReason?
}

// Written by hand because `@Selection` can't map an enum onto a discriminator column plus a value
// column. It mirrors the macro's expansion for a struct with these two columns.
extension Workflow.Status: _Selection {
  public struct TableColumns: TableDefinition {
    public typealias QueryValue = Workflow.Status

    public var name: TableColumn<QueryValue, Name> {
      TableColumn("status", keyPath: \.name)
    }
    public var attentionReason: TableColumn<QueryValue, Workflow.AttentionReason?> {
      TableColumn("attentionReason", keyPath: \.attentionReason)
    }

    public static var allColumns: [any TableColumnExpression] {
      QueryValue.columns.name._allColumns + QueryValue.columns.attentionReason._allColumns
    }
    public static var writableColumns: [any WritableTableColumnExpression] {
      QueryValue.columns.name._writableColumns + QueryValue.columns.attentionReason._writableColumns
    }
  }

  public struct Selection: TableExpression {
    public typealias QueryValue = Workflow.Status
    public let allColumns: [any QueryExpression]

    public init(
      name: some QueryExpression<Name>,
      attentionReason: some QueryExpression<Workflow.AttentionReason?>
    ) {
      allColumns = name._allColumns + attentionReason._allColumns
    }
  }

  public typealias QueryValue = Self
  public typealias From = Never

  public static var columns: TableColumns { TableColumns() }
  public static var tableName: String { "statuses" }
  public static var _columnWidth: Int { Name._columnWidth + Workflow.AttentionReason?._columnWidth }

  public init(decoder: inout some QueryDecoder) throws {
    let name = try decoder.decode(Self.columns.name)
    let attentionReason = try decoder.decode(Self.columns.attentionReason)
    guard let name else { throw QueryDecodingError.missingRequiredColumn }
    try self.init(name: name, attentionReason: attentionReason ?? nil)
  }
}
