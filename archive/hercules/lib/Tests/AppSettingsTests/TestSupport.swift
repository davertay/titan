import Agent

/// `profile` as a passing connect leaves it, having found `models` and `modelOptions`.
func connected(_ profile: AgentProfile, models: ConfigChoices = .empty, modelOptions: PerModelOptions = .empty) -> AgentProfile {
    var profile = profile
    profile.recordConnect(of: profile.launch, result: .passed(models: models, modelOptions: modelOptions))
    return profile
}
