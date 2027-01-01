import Design
import Store
import SwiftUI

/// Offers the title and slug the Design agent suggested once the Design Phase finishes, pre-filled and
/// editable, above the Workflow's current name for comparison. Use saves them as Workflow Settings does;
/// Keep Current changes nothing.
struct NameWorkflowView: View {
    let model: WorkflowContainerModel
    @Environment(\.dismiss) private var dismiss

    @State private var draft: WorkflowNameDraft

    init(model: WorkflowContainerModel, suggestion: WorkflowNameSuggestion) {
        self.model = model
        _draft = State(initialValue: WorkflowNameDraft(title: suggestion.title, slug: suggestion.slug))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    WorkflowNameFields(model: model, draft: $draft)
                } header: {
                    Text("Suggested by the Design agent")
                }
                Section("Current") {
                    LabeledContent("Title", value: model.rawTitle.isEmpty ? "None" : model.rawTitle)
                    if !model.isSlugLocked {
                        LabeledContent("Slug", value: model.rawSlug.isEmpty ? "None" : herculesBranch(model.rawSlug, prefix: model.branchPrefix))
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Keep Current", role: .cancel) {
                    model.keepCurrentName()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Use") {
                    model.useNameSuggestion(title: draft.title, slug: draft.slug)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(minWidth: 400, minHeight: 280)
        .navigationTitle("Name this Workflow")
    }
}
