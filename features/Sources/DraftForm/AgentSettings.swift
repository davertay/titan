public struct AgentSettings: Equatable, Sendable {
  public var model: String?
  public var effort: String?

  public init(model: String? = nil, effort: String? = nil) {
    self.model = model
    self.effort = effort
  }

  public var title: String? {
    let parts = [model, effort].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}

/// What the user can choose from. The field is disabled if there is nothing.
public struct AgentOptions: Equatable, Sendable {
  public var models: [String]
  public var efforts: [String]
  public var defaultAgent: AgentSettings

  /// Defaults to the first model and effort.
  public init(models: [String] = [], efforts: [String] = [], defaultAgent: AgentSettings? = nil) {
    self.models = models
    self.efforts = efforts
    self.defaultAgent = defaultAgent ?? AgentSettings(model: models.first, effort: efforts.first)
  }
}

extension AgentOptions {
  public static let sample = AgentOptions(
    models: ["Opus 5.6", "Fable 5.2", "Sonnet 5.6", "Haiku 5.5"],
    efforts: ["Low", "Medium", "High", "Max"],
    defaultAgent: AgentSettings(model: "Opus 5.6", effort: "High")
  )
}
