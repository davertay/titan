import Agent
import Dependencies
import Foundation
import Testing

@testable import PullRequests

@Suite("GitHubTokenClient — the GitHub identity gh runs with")
struct GitHubTokenClientTests {
    private static let gh = URL(fileURLWithPath: "/opt/homebrew/bin/gh")

    @Test func aSavedTokenBecomesGHToken() {
        let client = GitHubTokenClient(token: { "github_pat_123" }, setToken: { _ in })

        #expect(client.environment() == ["GH_TOKEN": "github_pat_123"])
    }

    @Test func noTokenLeavesTheEnvironmentAlone() {
        let client = GitHubTokenClient(token: { nil }, setToken: { _ in })

        #expect(client.environment().isEmpty)
    }

    /// The environment each `gh` call ran with, through a client whose Keychain holds `token`.
    private func ghEnvironments(token: String?) async -> [[String: String]] {
        let environments = LockIsolated<[[String: String]]>([])
        let client = PullRequestClient.gitHub(
            runner: ProcessRunner { _, arguments, environment, _ in
                environments.withValue { $0.append(environment) }
                return arguments == ["--version"]
                    ? ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\n")
                    : ProcessOutput(standardOutput: #"{"login":"octocat","html_url":"https://github.com/octocat"}"#)
            },
            inspect: { $0.path == Self.gh.path ? .found($0) : .notFound }
        )

        _ = await withDependencies {
            $0.appConfigClient.load = { AppConfig(gitHubCLIPath: Self.gh.path) }
            $0.gitHubTokenClient.token = { token }
        } operation: {
            await client.checkConnection()
        }
        return environments.value
    }

    @Test func withATokenEveryGhCallRunsWithIt() async {
        let environments = await ghEnvironments(token: "github_pat_123")

        #expect(environments.count == 2)
        #expect(environments.allSatisfy { $0["GH_TOKEN"] == "github_pat_123" && $0["PATH"] != nil })
        #expect(environments.allSatisfy { $0["GH_ENTERPRISE_TOKEN"] == nil })
    }

    @Test func withoutATokenGhRunsAsItsOwnLogin() async {
        let environments = await ghEnvironments(token: nil)

        #expect(environments.count == 2)
        #expect(environments.allSatisfy { Set($0.keys) == ["PATH"] })
    }

    // MARK: Agents

    /// What every agent process is given, with `token` in the Keychain, `customPath` in Settings, and
    /// `gh` at `installed` only. The login shell knows no `gh`.
    private func agentEnvironment(token: String?, customPath: String? = nil, installed: URL? = GitHubTokenClientTests.gh) async -> AgentEnvironment {
        let client = AgentEnvironmentClient.gitHub(
            runner: ProcessRunner { _, _, _, _ in ProcessOutput(standardOutput: "/usr/bin:/bin\n") },
            inspect: { $0.path == installed?.path ? .found($0) : .notFound }
        )
        return await withDependencies {
            $0.appConfigClient.load = { AppConfig(gitHubCLIPath: customPath) }
            $0.gitHubTokenClient.token = { token }
        } operation: {
            await client.environment()
        }
    }

    @Test func withATokenAgentsGetItAsGHTokenAndGhsDirectory() async {
        let environment = await agentEnvironment(token: "github_pat_123")

        #expect(environment == AgentEnvironment(
            variables: ["GH_TOKEN": "github_pat_123"], pathDirectories: ["/opt/homebrew/bin"]
        ))
    }

    @Test func withoutATokenAgentsGetOnlyGhsDirectory() async {
        let environment = await agentEnvironment(token: nil)

        #expect(environment == AgentEnvironment(pathDirectories: ["/opt/homebrew/bin"]))
    }

    @Test func agentsGetTheDirectoryOfTheCustomGh() async {
        let custom = URL(fileURLWithPath: "/Users/me/tools/gh/bin/gh")

        let environment = await agentEnvironment(token: "github_pat_123", customPath: custom.path, installed: custom)

        #expect(environment.pathDirectories == ["/Users/me/tools/gh/bin"])
        #expect(environment.variables == ["GH_TOKEN": "github_pat_123"])
    }

    @Test func withoutAGhAgentsStillGetTheToken() async {
        let environment = await agentEnvironment(token: "github_pat_123", installed: nil)

        #expect(environment == AgentEnvironment(variables: ["GH_TOKEN": "github_pat_123"]))
    }

    @Test func theTokenIsReadAfreshForEachAgent() async {
        let keychain = LockIsolated<String?>("github_pat_123")
        let client = AgentEnvironmentClient.gitHub(
            runner: ProcessRunner { _, _, _, _ in ProcessOutput() },
            inspect: { _ in .notFound }
        )

        let (saved, cleared) = await withDependencies {
            $0.gitHubTokenClient.token = { keychain.value }
        } operation: {
            let saved = await client.environment()
            keychain.setValue(nil)
            return (saved, await client.environment())
        }

        #expect(saved.variables == ["GH_TOKEN": "github_pat_123"])
        #expect(cleared.variables.isEmpty)
    }
}
