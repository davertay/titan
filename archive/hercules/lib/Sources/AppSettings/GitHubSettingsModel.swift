import Agent
import Dependencies
import Foundation
import Observation
import PullRequests

/// Backs ``GitHubSettingsTab``. Loads the custom GitHub CLI path, the branch prefix and whether a token is
/// saved on appear, and writes the path and prefix back through ``AppConfigClient`` on every change. It
/// owns only those fields of the config: the rest is ``AgentSettingsModel``'s.
@MainActor
@Observable
public final class GitHubSettingsModel {
    /// The custom GitHub CLI path as typed; blank means auto-detect.
    private(set) var cliPath = ""
    /// The branch prefix as typed; blank means the default, `hercules`.
    private(set) var branchPrefix = ""
    /// Where auto-detection finds the GitHub CLI, or `nil` until it has looked.
    private(set) var detectedCLI: ToolLocation?
    /// Whether a GitHub token is saved in the Keychain. The token itself is never held here.
    private(set) var hasToken = false
    /// Why the Keychain last refused to save or clear the token.
    private(set) var tokenError: String?
    /// The GitHub connection's latest Test this session. Cleared when the custom path or token changes.
    private(set) var test: GitHubTest?
    /// Identifies the Test in flight, so an outcome for a path or token since changed is dropped.
    @ObservationIgnored private var testID: UUID?

    @ObservationIgnored
    @Dependency(\.appConfigClient) private var appConfigClient
    @ObservationIgnored
    @Dependency(\.pullRequestClient) private var pullRequestClient
    @ObservationIgnored
    @Dependency(\.gitHubTokenClient) private var gitHubTokenClient

    public init() {}

    /// Populates the custom path and branch prefix from the persisted config, and whether a token is saved
    /// from the Keychain.
    func load() {
        let config = appConfigClient.load()
        cliPath = config.gitHubCLIPath ?? ""
        branchPrefix = config.branchPrefix ?? ""
        hasToken = gitHubTokenClient.token() != nil
    }

    /// The prefix new Workflows' branches get: ``branchPrefix`` made git-safe, or the default.
    var resolvedBranchPrefix: String {
        AppConfig(branchPrefix: branchPrefix).resolvedBranchPrefix
    }

    /// Sets the prefix of the branches new Workflows are created on; blank goes back to the default.
    /// Existing Workflows keep the prefix they were created with. Saved as typed, and made git-safe when
    /// a Workflow is created.
    func setBranchPrefix(_ prefix: String) {
        guard prefix != branchPrefix else { return }
        branchPrefix = prefix
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        try? appConfigClient.update { $0.branchPrefix = trimmed.isEmpty ? nil : trimmed }
    }

    /// Writes the custom path back through ``AppConfigClient``, leaving the rest of the config as it is
    /// saved. Swallows write errors, matching the tolerant read path.
    private func save() {
        let path = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        try? appConfigClient.update { $0.gitHubCLIPath = path.isEmpty ? nil : path }
    }

    /// Sets the custom GitHub CLI path, which overrides auto-detection; blank clears it. Clears the
    /// connection's Test, which was of the old path.
    func setCLIPath(_ path: String) {
        guard path != cliPath else { return }
        cliPath = path
        clearTest()
        save()
    }

    /// Saves `token` to the Keychain, so `gh` acts as its account; blank does nothing. Clears the
    /// connection's Test, which was of the old identity.
    func setToken(_ token: String) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        updateToken(token)
    }

    /// Removes the token from the Keychain, so `gh` acts as its own login again.
    func clearToken() {
        updateToken(nil)
    }

    private func updateToken(_ token: String?) {
        do {
            try gitHubTokenClient.setToken(token)
            tokenError = nil
        } catch {
            tokenError = error.localizedDescription
        }
        hasToken = gitHubTokenClient.token() != nil
        clearTest()
    }

    private func clearTest() {
        test = nil
        testID = nil
    }

    /// Looks for the GitHub CLI where auto-detection would find it.
    func detectCLI() async {
        detectedCLI = await pullRequestClient.detectTool()
    }

    /// Tests the GitHub connection with the saved path and token. An outcome for a path or token the
    /// user has since changed is dropped.
    func runTest() async {
        let id = UUID()
        testID = id
        test = .running
        let check = await pullRequestClient.checkConnection()
        guard testID == id else { return }
        test = .finished(check)
    }
}

#if DEBUG
extension GitHubSettingsModel {
    /// The GitHub CLI where previews find it.
    public static let previewTool = URL(fileURLWithPath: "/opt/homebrew/bin/gh")

    /// A loaded model for previews, over an in-memory config and a stub Keychain holding `token`, that
    /// refuses to save or clear it with `keychainRefusal`. Auto-detection finds `detected`, and a Test
    /// finds `check`. Reach a Test or a Keychain refusal by calling ``runTest()`` or
    /// ``setToken(_:)`` on it.
    public static func preview(
        detected: ToolLocation = .found(previewTool),
        check: ConnectionCheck = .connected(Connection(
            tool: previewTool, version: "2.62.0 (2024-11-14)", account: "octocat", host: "github.com"
        )),
        token: String? = nil,
        keychainRefusal: (any Error)? = nil
    ) -> GitHubSettingsModel {
        let keychain = LockIsolated(token)
        let model = withDependencies {
            $0.appConfigClient = .previewValue
            $0.pullRequestClient = .previewValue
            $0.pullRequestClient.detectTool = { detected }
            $0.pullRequestClient.checkConnection = { check }
            $0.gitHubTokenClient = GitHubTokenClient(
                token: { keychain.value },
                setToken: { token in
                    if let keychainRefusal { throw keychainRefusal }
                    keychain.setValue(token)
                }
            )
        } operation: {
            GitHubSettingsModel()
        }
        model.load()
        return model
    }
}
#endif
