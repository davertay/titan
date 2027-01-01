/// An Agent profile's login hint as Settings shows it.
enum LoginHint: Equatable, Sendable {
    /// Quiet help under Connect Agent, before the profile has connected or failed to.
    case beforeConnecting(String)
    /// Beside the failure of the profile's last connect.
    case withFailure(String)
    /// The fix, under the headline "Not logged in", for an agent that says it isn't logged in.
    case notLoggedIn(String)
}
