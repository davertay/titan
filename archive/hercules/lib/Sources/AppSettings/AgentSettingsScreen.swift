import Agent

/// A screen pushed onto the Agents tab's list of profiles.
public enum AgentSettingsScreen: Hashable, Sendable {
    /// One profile's detail.
    case profile(AgentProfile.ID)
    /// The choice of profile and of its values for all Phases, or for each one.
    case phaseSetup
}
