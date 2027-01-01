import Agent
import SwiftUI

/// One Agent profile: how it starts, its connection status, its login hint, and its actions.
struct AgentProfileDetail: View {
    let id: AgentProfile.ID
    let model: AgentSettingsModel

    var body: some View {
        AgentSettingsScreenContainer(title: profile?.name ?? "Agent Profile", model: model) {
            if let profile {
                form(profile, connect: model.connects[profile.id])
            } else {
                ContentUnavailableView("No Agent profile", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
    }

    private var profile: AgentProfile? {
        model.profiles.first { $0.id == id }
    }

    private func form(_ profile: AgentProfile, connect: ProfileConnect?) -> some View {
        Form {
            Section {
                LabeledContent("Name", value: profile.name)
                LabeledContent("Command") {
                    Text(profile.command)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("Arguments") {
                    Text(profile.arguments.joined(separator: " "))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            }

            Section {
                HStack(alignment: .firstTextBaseline) {
                    AgentProfileStatus(profile: profile, connect: connect)
                    Spacer()
                    Button(profile.isConnected ? "Update Connection" : "Connect Agent") {
                        Task { await model.connectProfile(profile) }
                    }
                    .disabled(connect == .running)
                }
                switch model.loginHint(for: profile) {
                case .beforeConnecting(let hint):
                    Label(hint, systemImage: "person.badge.key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .withFailure(let hint):
                    if case .finished(let result) = connect {
                        AgentProfileConnectFailure(result: result)
                    }
                    Label(hint, systemImage: "person.badge.key")
                        .font(.callout)
                case .notLoggedIn(let hint):
                    FailureMessage(message: AgentProfileConnectFailure.notLoggedIn)
                    Label(hint, systemImage: "person.badge.key")
                        .font(.callout)
                case nil:
                    EmptyView()
                }
            }

            Section {
                HStack {
                    Button("Edit") {
                        model.editProfile(profile)
                    }
                    Spacer()
                    Button("Delete", role: .destructive) {
                        model.deleteProfile(profile)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Why connecting an Agent profile failed.
private struct AgentProfileConnectFailure: View {
    /// Shown when the agent isn't logged in, whether a connect just found that or the profile remembers it.
    static let notLoggedIn = "Not logged in"

    let result: AgentProfileConnectResult

    var body: some View {
        FailureMessage(message: message, detail: stderrTail)
    }

    private var stderrTail: String? {
        switch result {
        case .handshakeFailed(_, let stderrTail), .sessionNotCreated(_, let stderrTail), .promptFailed(_, let stderrTail):
            stderrTail
        default: nil
        }
    }

    private var message: String {
        switch result {
        case .passed:
            "Passed."
        case .missingCapabilities(let capabilities):
            "The agent doesn't support \(capabilities.map(\.title).formatted(.list(type: .and)))."
        case .commandNotFound(let command):
            "No command named “\(command)” was found. Install the agent, or give its full path."
        case .commandNotExecutable(let path):
            "“\(path)” can't be run: it isn't an executable file."
        case .handshakeFailed(let reason, _):
            reason
        case .sessionNotCreated(let reason, _):
            reason
        case .promptFailed(let reason, _):
            reason
        case .notLoggedIn:
            Self.notLoggedIn
        }
    }
}

#if DEBUG
#Preview("Connected") {
    AgentProfileDetail(id: AgentProfile.claudeAgentACP.id, model: .preview())
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Not logged in") {
    AgentProfileDetail(id: AgentProfile.codexACP.id, model: .preview())
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Never connected") {
    AgentProfileDetail(id: AgentProfile.openCode.id, model: .preview())
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Connect failed") {
    let model = AgentSettingsModel.preview(connector: AgentProfileConnector(run: { _ in
        .handshakeFailed(
            reason: "The agent exited before the ACP handshake finished.",
            stderrTail: """
            error: unknown command 'acp'
            Run 'opencode --help' for a list of commands.
            """
        )
    }))
    AgentProfileDetail(id: AgentProfile.openCode.id, model: model)
        .frame(minWidth: 560, minHeight: 520)
        .task { await model.connectProfile(.openCode) }
}
#endif
