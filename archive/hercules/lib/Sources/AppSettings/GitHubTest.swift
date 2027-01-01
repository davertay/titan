import PullRequests

/// The GitHub connection's Test as Settings shows it.
enum GitHubTest: Equatable, Sendable {
    case running
    case finished(ConnectionCheck)
}
