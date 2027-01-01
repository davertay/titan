import Agent
import Dependencies
import Foundation
import PullRequests
import Store
import Testing

@testable import AppSettings

@MainActor
@Suite("GitHubSettingsModel")
struct GitHubSettingsModelTests {

    // MARK: - GitHub

    nonisolated private static let gh = URL(fileURLWithPath: "/opt/homebrew/bin/gh")

    private func model(_ config: AppConfig, saved: LockIsolated<AppConfig?> = LockIsolated(nil)) -> GitHubSettingsModel {
        let model = withDependencies {
            $0.appConfigClient = .inMemory(config, saved: saved)
        } operation: {
            GitHubSettingsModel()
        }
        model.load()
        return model
    }

    @Test func theCustomGitHubCLIPathLoadsAndPersists() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(gitHubCLIPath: "/Users/me/bin/gh"), saved: saved)
        #expect(model.cliPath == "/Users/me/bin/gh")

        model.setCLIPath(" ~/bin/gh ")
        #expect(saved.value?.gitHubCLIPath == "~/bin/gh")

        model.setCLIPath("  ")
        #expect(saved.value?.gitHubCLIPath == nil)
        // Clearing the path leaves the Agent profiles as they were.
        #expect(saved.value?.agentProfiles == AppConfig().agentProfiles)
    }

    @Test func theBranchPrefixLoadsAndPersists() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(branchPrefix: "dt"), saved: saved)
        #expect(model.branchPrefix == "dt")
        #expect(model.resolvedBranchPrefix == "dt")

        model.setBranchPrefix(" Users/DT ")
        #expect(saved.value?.branchPrefix == "Users/DT")
        #expect(model.resolvedBranchPrefix == "users/dt")

        model.setBranchPrefix("  ")
        #expect(saved.value?.branchPrefix == nil)
        #expect(model.resolvedBranchPrefix == "hercules")
        // Clearing the prefix leaves the Agent profiles as they were.
        #expect(saved.value?.agentProfiles == AppConfig().agentProfiles)
    }

    @Test func detectionShowsWhereGhWasFound() async {
        let model = withDependencies {
            $0.appConfigClient = .testValue
            $0.pullRequestClient.detectTool = { .found(Self.gh) }
        } operation: {
            GitHubSettingsModel()
        }
        #expect(model.detectedCLI == nil)

        await model.detectCLI()

        #expect(model.detectedCLI == .found(Self.gh))
    }

    @Test func testingGitHubShowsWhatTheCheckFound() async {
        let connected = ConnectionCheck.connected(Connection(
            tool: Self.gh, version: "2.62.0 (2024-11-14)", account: "octocat", host: "github.com"
        ))
        let model = withDependencies {
            $0.appConfigClient = .testValue
            $0.pullRequestClient.checkConnection = { connected }
        } operation: {
            GitHubSettingsModel()
        }

        await model.runTest()

        #expect(model.test == .finished(connected))
    }

    @Test func changingTheCustomPathClearsTheTestAndDropsOneInFlight() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = withDependencies {
            $0.appConfigClient = .testValue
            $0.pullRequestClient.checkConnection = {
                for await _ in gate { break }
                return .unavailable(.notFound)
            }
        } operation: {
            GitHubSettingsModel()
        }

        let test = Task { await model.runTest() }
        while model.test != .running { await Task.yield() }
        model.setCLIPath("/Users/me/bin/gh")
        #expect(model.test == nil)
        open.yield()
        await test.value

        #expect(model.test == nil)
    }

    // MARK: - GitHub token

    /// A GitHub Settings model over a stub Keychain holding `keychain`, whose Test reports the account the
    /// token in the Keychain acts as, or the ambient one without a token.
    private func tokenModel(
        keychain: LockIsolated<String?>,
        saved: LockIsolated<AppConfig?> = LockIsolated(nil),
        refusal: (any Error)? = nil
    ) -> GitHubSettingsModel {
        let model = withDependencies {
            $0.appConfigClient = .inMemory(saved: saved)
            $0.gitHubTokenClient.token = { keychain.value }
            $0.gitHubTokenClient.setToken = { token in
                if let refusal { throw refusal }
                keychain.setValue(token)
            }
            $0.pullRequestClient.checkConnection = {
                .connected(Connection(
                    tool: Self.gh, version: "2.62.0", account: keychain.value == nil ? "ambient" : "token-account", host: "github.com"
                ))
            }
        } operation: {
            GitHubSettingsModel()
        }
        model.load()
        return model
    }

    private static func account(_ test: GitHubTest?) -> String? {
        guard case .finished(.connected(let connection)) = test else { return nil }
        return connection.account
    }

    @Test func aSavedTokenShowsAsSetOnLoad() {
        #expect(tokenModel(keychain: LockIsolated("github_pat_123")).hasToken)
        #expect(!tokenModel(keychain: LockIsolated(nil)).hasToken)
    }

    @Test func savingATokenSwitchesTheTestToItsAccountAndClearingGoesBack() async {
        let keychain = LockIsolated<String?>(nil)
        let saved = LockIsolated<AppConfig?>(nil)
        let model = tokenModel(keychain: keychain, saved: saved)
        await model.runTest()
        #expect(Self.account(model.test) == "ambient")

        model.setToken("  github_pat_123\n")
        #expect(keychain.value == "github_pat_123")
        #expect(model.hasToken)
        #expect(model.test == nil)
        await model.runTest()
        #expect(Self.account(model.test) == "token-account")

        model.clearToken()
        #expect(keychain.value == nil)
        #expect(!model.hasToken)
        #expect(model.test == nil)
        await model.runTest()
        #expect(Self.account(model.test) == "ambient")

        // The token only ever reaches the Keychain, never the config file.
        #expect(saved.value == nil)
    }

    @Test func aBlankTokenIsntSaved() {
        let keychain = LockIsolated<String?>(nil)
        let model = tokenModel(keychain: keychain)

        model.setToken("   ")

        #expect(keychain.value == nil)
        #expect(!model.hasToken)
    }

    @Test func aKeychainRefusalIsShown() {
        struct Refused: Error, LocalizedError {
            var errorDescription: String? { "The Keychain refused: User interaction is not allowed." }
        }
        let model = tokenModel(keychain: LockIsolated(nil), refusal: Refused())

        model.setToken("github_pat_123")

        #expect(!model.hasToken)
        #expect(model.tokenError == "The Keychain refused: User interaction is not allowed.")
    }

    @Test func changingTheTokenDropsATestInFlight() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = withDependencies {
            $0.appConfigClient = .testValue
            $0.gitHubTokenClient.setToken = { _ in }
            $0.pullRequestClient.checkConnection = {
                for await _ in gate { break }
                return .unavailable(.notFound)
            }
        } operation: {
            GitHubSettingsModel()
        }

        let test = Task { await model.runTest() }
        while model.test != .running { await Task.yield() }
        model.setToken("github_pat_123")
        open.yield()
        await test.value

        #expect(model.test == nil)
    }

    // MARK: - Saving alongside the Agents side

    /// The GitHub and Agents-side models of one Settings window, each loaded from `config` before the
    /// other saves, over a config both write to.
    private func models(_ config: AppConfig) -> (gitHub: GitHubSettingsModel, agents: AgentSettingsModel, saved: LockIsolated<AppConfig?>) {
        let saved = LockIsolated<AppConfig?>(nil)
        let (gitHub, agents) = withDependencies {
            $0.appConfigClient = .inMemory(config, saved: saved)
            $0.agentProfileConnector.run = { _ in .passed(models: .empty) }
        } operation: {
            (GitHubSettingsModel(), AgentSettingsModel())
        }
        gitHub.load()
        agents.load()
        return (gitHub, agents, saved)
    }

    @Test func theAgentsSideKeepsTheGitHubCLIPath() async {
        let (gitHub, agents, saved) = models(AppConfig(agentProfiles: [connected(.claudeAgentACP), .codexACP]))

        gitHub.setCLIPath("/Users/me/bin/gh")

        await agents.connectProfile(agents.profiles[1])
        #expect(saved.value?.agentProfiles[1].isConnected == true)
        #expect(saved.value?.gitHubCLIPath == "/Users/me/bin/gh")

        agents.chooseAgentProfile(AgentProfile.claudeAgentACP.id, for: .allPhases)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id))
        #expect(saved.value?.gitHubCLIPath == "/Users/me/bin/gh")

        agents.deleteProfile(agents.profiles[0])
        #expect(saved.value?.agentProfiles.map(\.id) == [AgentProfile.codexACP.id])
        #expect(saved.value?.gitHubCLIPath == "/Users/me/bin/gh")
    }

    @Test func theGitHubSideKeepsTheAgentsSidesChanges() {
        let (gitHub, agents, saved) = models(AppConfig(
            agentProfiles: [connected(.claudeAgentACP)],
            allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id)
        ))

        agents.useAllPhasesChoice(false)
        gitHub.setCLIPath("/Users/me/bin/gh")

        #expect(saved.value?.gitHubCLIPath == "/Users/me/bin/gh")
        #expect(saved.value?.usesAllPhasesAgentChoice == false)
        #expect(saved.value?.phaseAgentChoices[.execute] == .init(profile: AgentProfile.claudeAgentACP.id))
    }
}
