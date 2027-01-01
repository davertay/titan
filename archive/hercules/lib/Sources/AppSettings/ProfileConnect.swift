import Agent

/// An Agent profile's connect as Settings shows it.
enum ProfileConnect: Equatable, Sendable {
    case running
    case finished(AgentProfileConnectResult)
}
