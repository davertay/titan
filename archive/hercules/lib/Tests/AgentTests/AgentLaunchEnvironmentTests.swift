import ACP
import Foundation
import Testing

@testable import Agent

/// The environment an agent process starts with: what Hercules adds, beneath the Agent profile's own.
@Suite("AgentLaunch — the agent's environment")
struct AgentLaunchEnvironmentTests {
    private static let inheritedPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// The environment the process for `launch` is given, `added` on top of the app's.
    private func environment(
        _ launch: AgentLaunch = AgentLaunch(command: "/bin/sh"),
        adding added: AgentEnvironment
    ) throws -> [String: String] {
        try launch.process(adding: added, inheritedPath: Self.inheritedPath).get().environment
    }

    @Test func aTokenIsGivenAsGHTokenWithGhsDirectoryOnThePath() throws {
        let environment = try environment(adding: AgentEnvironment(
            variables: ["GH_TOKEN": "github_pat_123"], pathDirectories: ["/opt/homebrew/bin"]
        ))

        #expect(environment == [
            "GH_TOKEN": "github_pat_123",
            "PATH": "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + Self.inheritedPath,
        ])
        #expect(environment["GH_ENTERPRISE_TOKEN"] == nil)
    }

    @Test func withoutATokenOnlyThePathIsSet() throws {
        let environment = try environment(adding: AgentEnvironment(pathDirectories: ["/opt/homebrew/bin"]))

        #expect(Set(environment.keys) == ["PATH"])
    }

    @Test func aCustomGhsDirectoryGoesOnThePathAheadOfHomebrews() throws {
        let environment = try environment(adding: AgentEnvironment(pathDirectories: ["/Users/me/tools/gh/bin"]))

        #expect(environment["PATH"] == "/Users/me/tools/gh/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + Self.inheritedPath)
    }

    @Test func ghsDirectoryAlreadyOnTheInheritedPathKeepsItsPlace() throws {
        let environment = try environment(adding: AgentEnvironment(pathDirectories: ["/usr/bin"]))

        #expect(environment["PATH"] == "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:" + Self.inheritedPath)
    }

    @Test func theProfilesOwnPathAndTokenWin() throws {
        let launch = AgentLaunch(
            command: "/bin/sh",
            environment: ["PATH": "/profile/bin", "GH_TOKEN": "profile-token", "MY_AGENT_HOME": "/tmp/agent"]
        )

        let environment = try environment(launch, adding: AgentEnvironment(
            variables: ["GH_TOKEN": "github_pat_123"], pathDirectories: ["/Users/me/tools/gh/bin"]
        ))

        #expect(environment == ["PATH": "/profile/bin", "GH_TOKEN": "profile-token", "MY_AGENT_HOME": "/tmp/agent"])
    }
}
