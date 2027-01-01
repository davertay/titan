import Agent
import SwiftUI

/// Adds or edits an Agent profile. There are no credential fields: an agent logs in through its own CLI.
/// Edits its own copy of the draft, so the model only sees it on commit.
struct AgentProfileEditor: View {
    @State private var draft: AgentProfileDraft
    let commit: (AgentProfileDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    init(draft: AgentProfileDraft, commit: @escaping (AgentProfileDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.commit = commit
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("My Agent"))
                    TextField("Command", text: $draft.command, prompt: Text("claude-agent-acp"))
                        .font(.body.monospaced())
                } footer: {
                    Text("A full path, or a name found on PATH. Changing the command, arguments or environment disconnects the profile until it connects again.")
                        .foregroundStyle(.secondary)
                }

                Section("Arguments") {
                    ForEach($draft.arguments) { $argument in
                        HStack {
                            TextField("Argument", text: $argument.value, prompt: Text("--flag"))
                                .font(.body.monospaced())
                            removeButton { draft.arguments.removeAll { $0.id == argument.id } }
                        }
                    }
                    Button("Add Argument") {
                        draft.arguments.append(AgentProfileDraft.Argument())
                    }
                }

                Section("Environment") {
                    ForEach($draft.environment) { $variable in
                        HStack {
                            TextField("Name", text: $variable.name, prompt: Text("NAME"))
                                .font(.body.monospaced())
                            TextField("Value", text: $variable.value, prompt: Text("value"))
                                .font(.body.monospaced())
                            removeButton { draft.environment.removeAll { $0.id == variable.id } }
                        }
                    }
                    Button("Add Variable") {
                        draft.environment.append(AgentProfileDraft.Variable())
                    }
                }

                Section {
                    TextField("Login hint", text: $draft.loginHint, prompt: Text("Run `my-agent login`."), axis: .vertical)
                } footer: {
                    Text("Where to log in. Hercules never asks for or stores credentials.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Add" : "Save") { commit(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canCommit)
            }
            .padding()
        }
        .frame(minWidth: 480, minHeight: 480)
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Remove")
    }
}

#if DEBUG
#Preview("New profile") {
    AgentProfileEditor(draft: AgentProfileDraft(), commit: { _ in })
}

#Preview("Editing") {
    AgentProfileEditor(
        draft: AgentProfileDraft(AgentProfile(
            name: "Claude (Bedrock)",
            command: "/opt/homebrew/bin/claude-agent-acp",
            arguments: ["--model", "opus", "--verbose"],
            environment: ["CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": "us-east-1"],
            loginHint: "Sign in with `aws sso login`."
        )),
        commit: { _ in }
    )
}
#endif
