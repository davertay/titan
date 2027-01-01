import ACP

/// The values an agent offers for one of its select config options, such as its models, as connecting
/// a profile found them. Grouped values are flattened, in the agent's order.
public struct ConfigChoices: Codable, Equatable, Sendable {
    /// One value the agent offers.
    public struct Choice: Codable, Equatable, Sendable {
        /// What `session/set_config_option` sends to pick it.
        public var value: String
        public var name: String
        public var description: String?

        public init(value: String, name: String, description: String? = nil) {
            self.value = value
            self.name = name
            self.description = description
        }
    }

    public var choices: [Choice]
    /// The value the agent starts a Session on, or `nil` when it offers no such option.
    public var defaultValue: String?

    public init(choices: [Choice], defaultValue: String?) {
        self.choices = choices
        self.defaultValue = defaultValue
    }

    /// The choice the agent starts a Session on, or `nil` when it has no default or one it doesn't list.
    /// Settings names it beside "Agent default", so the user can see which model that is.
    public var defaultChoice: Choice? {
        choices.first { $0.value == defaultValue }
    }

    /// Whether the agent offers `value`.
    public func offers(_ value: String) -> Bool {
        choices.contains { $0.value == value }
    }

    /// What an agent that doesn't offer the option has.
    public static let empty = ConfigChoices(choices: [], defaultValue: nil)
}

/// The Effort and Fast mode options an agent offers on one model, as connecting a profile found them: each
/// `nil` when the agent doesn't offer it on that model.
public struct ModelOptions: Codable, Equatable, Sendable {
    public var effort: ConfigChoices?
    public var fastMode: ConfigChoices?

    public init(effort: ConfigChoices? = nil, fastMode: ConfigChoices? = nil) {
        self.effort = effort
        self.fastMode = fastMode
    }

    /// The options in an agent's answer opening a Session or setting one of its config options.
    public init(_ configOptions: [SessionConfigOption]) {
        self.init(effort: configOptions.effortOption?.choices, fastMode: configOptions.fastModeOption?.choices)
    }
}

/// Each model's Effort and Fast mode options, as connecting a profile found them.
public struct PerModelOptions: Codable, Equatable, Sendable {
    /// The agent's default model's, from `session/new`: what "Agent default" runs with.
    public var agentDefault: ModelOptions
    /// Keyed by the model's value. A model the agent wouldn't switch to, or that it answered with no
    /// options for, has none.
    public var models: [String: ModelOptions]

    public init(agentDefault: ModelOptions = ModelOptions(), models: [String: ModelOptions] = [:]) {
        self.agentDefault = agentDefault
        self.models = models
    }

    /// The options on `model`, or on the agent's default model with `nil`: none for a model
    /// connecting the profile didn't find.
    public func options(on model: String?) -> ModelOptions {
        guard let model else { return agentDefault }
        return models[model] ?? ModelOptions()
    }

    /// What an agent that offers neither option, on any model, has.
    public static let empty = PerModelOptions()
}

/// One of an agent's select config options, as `session/new`, `session/resume` or `session/load` reports
/// it: its id, which `session/set_config_option` names, and its values.
public struct SelectConfigOption: Equatable, Sendable {
    public var id: SessionConfigId
    public var choices: ConfigChoices
}

extension [SessionConfigOption] {
    /// The first select option in `category`, with its grouped values flattened, or `nil` when the agent
    /// offers none.
    public func select(_ category: SessionConfigOptionCategory) -> SelectConfigOption? {
        for option in self where option.category == category {
            guard case .select(let select) = option.variant else { continue }
            let options: [SessionConfigSelectOption] = switch select.options {
            case .ungrouped(let options): options
            case .grouped(let groups): groups.flatMap(\.options)
            }
            return SelectConfigOption(
                id: option.id,
                choices: ConfigChoices(
                    choices: options.map { ConfigChoices.Choice(value: $0.value, name: $0.name, description: $0.description) },
                    defaultValue: select.currentValue
                )
            )
        }
        return nil
    }

    /// The agent's `model` option: see ``select(_:)``.
    public var modelOption: SelectConfigOption? {
        select(.model)
    }

    /// The agent's Effort option, its first in category `thought_level`: see ``select(_:)``.
    public var effortOption: SelectConfigOption? {
        select(.thoughtLevel)
    }

    /// The agent's Fast mode option, its first in category `model_config`: see ``select(_:)``.
    public var fastModeOption: SelectConfigOption? {
        select(.modelConfig)
    }
}
