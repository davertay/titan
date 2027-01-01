import Dependencies
import Foundation

/// How long a Harness is given to exit once its input is closed before it is signalled, and then
/// `SIGKILL`ed. Injectable so tests can shorten the wait.
private enum HarnessTeardownGraceKey: DependencyKey {
    static let liveValue: Duration = .seconds(5)
    static let testValue: Duration = .milliseconds(200)
}

extension DependencyValues {
    var harnessTeardownGrace: Duration {
        get { self[HarnessTeardownGraceKey.self] }
        set { self[HarnessTeardownGraceKey.self] = newValue }
    }
}
