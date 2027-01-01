import PullRequests
import SwiftUI

/// Where the GitHub CLI is, an optional token for it to act as, and a Test of the account it acts as.
struct GitHubSettingsTab: View {
    let model: GitHubSettingsModel
    /// The token as typed, until it is saved to the Keychain and forgotten here.
    @State private var token = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("Detected") {
                    switch model.detectedCLI {
                    case nil:
                        ProgressView()
                            .controlSize(.small)
                    case .found(let url):
                        Text(url.path)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    case .notExecutable(let url):
                        Text("\(url.path) isn't executable")
                            .foregroundStyle(.secondary)
                    case .notFound, .customPathNotFound:
                        Text("Not found")
                            .foregroundStyle(.secondary)
                    }
                }
                TextField("Custom path", text: Binding(
                    get: { model.cliPath },
                    set: { model.setCLIPath($0) }
                ), prompt: Text("Use the detected path"))
                .font(.body.monospaced())
            } header: {
                Text("GitHub CLI")
            } footer: {
                Text("Hercules uses the GitHub CLI (gh) for pull requests, and looks for it in \(PullRequestClient.wellKnownToolDirectories.joined(separator: ", ")), then your login shell's PATH. A custom path replaces that search.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if model.hasToken {
                    LabeledContent("Token") {
                        HStack {
                            Label("Saved in the Keychain", systemImage: "key.fill")
                                .foregroundStyle(.secondary)
                            Button("Clear") { model.clearToken() }
                        }
                    }
                } else {
                    HStack {
                        SecureField("Token", text: $token, prompt: Text("Use gh's own login"))
                            .font(.body.monospaced())
                            .onSubmit(saveToken)
                        Button("Save", action: saveToken)
                            .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let error = model.tokenError {
                    FailureMessage(message: error)
                }
            } header: {
                Text("Personal Access Token")
            } footer: {
                Text("""
                Optional. Set a token to act as a different account, or with narrower permissions, than gh's own login. \
                It's stored only in your Keychain and applies to github.com; GitHub Enterprise Server repositories always use gh's login.

                A fine-grained token needs these repository permissions: Pull requests (read and write), Issues (read), and Metadata (read).

                `git push` doesn't use this token: it keeps using your own git credentials.
                """)
                .foregroundStyle(.secondary)
            }

            Section {
                TextField("Prefix", text: Binding(
                    get: { model.branchPrefix },
                    set: { model.setBranchPrefix($0) }
                ), prompt: Text("hercules"))
                .font(.body.monospaced())
            } header: {
                Text("Branches")
            } footer: {
                Text("New Workflows push their pull request branches as `\(model.resolvedBranchPrefix)/<slug>`. Existing Workflows keep the prefix they were created with.")
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text("Runs gh --version and gh api user.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.test == .running {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button("Test") {
                        Task { await model.runTest() }
                    }
                    .disabled(model.test == .running)
                }
                if case .finished(let check) = model.test {
                    GitHubTestResult(check: check)
                }
            } header: {
                Text("Connection")
            } footer: {
                Text("Pull requests are opened as the token's account when a token is saved, otherwise as the account gh is logged in as. Run `gh auth login` in Terminal to change that.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await model.detectCLI() }
    }

    private func saveToken() {
        model.setToken(token)
        token = ""
    }
}

/// What the GitHub connection's Test found: the account gh acts as, or why it couldn't say.
private struct GitHubTestResult: View {
    let check: ConnectionCheck

    var body: some View {
        switch check {
        case .connected(let connection):
            VStack(alignment: .leading, spacing: 4) {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                LabeledContent("Path", value: connection.tool.path)
                LabeledContent("Version", value: connection.version)
                LabeledContent("Account", value: "\(connection.account) on \(connection.host)")
            }
            .textSelection(.enabled)
        case .unavailable(let location):
            FailureMessage(markdown: LocalizedStringKey(message(for: location)))
        case .failed(let failure):
            FailureMessage(
                markdown: LocalizedStringKey("`\(failure.command)` failed (\(failure.tool.path)):"),
                detail: failure.message
            )
        }
    }

    private func message(for location: ToolLocation) -> String {
        switch location {
        case .found(let url):
            "Found gh at \(url.path)."
        case .notFound:
            "The GitHub CLI (gh) wasn't found. Install it with `brew install gh`, or set its path above."
        case .customPathNotFound(let path):
            "Nothing was found at “\(path)”. Correct the custom path, or clear it to use the detected one."
        case .notExecutable(let url):
            "“\(url.path)” can't be run: it isn't an executable file."
        }
    }
}

#if DEBUG
#Preview("Detected, no token") {
    GitHubSettingsTab(model: .preview())
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Token saved") {
    GitHubSettingsTab(model: .preview(token: "github_pat_preview"))
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Test connected") {
    let model = GitHubSettingsModel.preview()
    GitHubSettingsTab(model: model)
        .frame(minWidth: 560, minHeight: 520)
        .task { await model.runTest() }
}

#Preview("Test failed") {
    let model = GitHubSettingsModel.preview(check: .failed(CommandFailure(
        tool: GitHubSettingsModel.previewTool,
        command: "gh api user",
        message: """
        HTTP 401: Bad credentials (https://api.github.com/user)
        Try authenticating with:  gh auth login
        """
    )))
    GitHubSettingsTab(model: model)
        .frame(minWidth: 560, minHeight: 520)
        .task { await model.runTest() }
}

#Preview("gh not found") {
    let model = GitHubSettingsModel.preview(detected: .notFound, check: .unavailable(.notFound))
    GitHubSettingsTab(model: model)
        .frame(minWidth: 560, minHeight: 520)
        .task { await model.runTest() }
}

#Preview("Keychain error") {
    let model = GitHubSettingsModel.preview(keychainRefusal: PreviewKeychainRefusal())
    GitHubSettingsTab(model: model)
        .frame(minWidth: 560, minHeight: 520)
        .task { model.setToken("github_pat_preview") }
}

/// The Keychain refusing to save a token, as previews show it.
private struct PreviewKeychainRefusal: LocalizedError {
    var errorDescription: String? { "The Keychain refused: User interaction is not allowed." }
}
#endif
