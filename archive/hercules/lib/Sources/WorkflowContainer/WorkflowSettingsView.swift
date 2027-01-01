import Store
import SwiftUI

/// Per-Workflow settings, presented as a sheet from the toolbar. Built as a `Form` so future settings
/// drop in.
struct WorkflowSettingsView: View {
    let model: WorkflowContainerModel
    @Environment(\.dismiss) private var dismiss

    /// Edited locally and only committed on Done, so Cancel discards.
    @State private var draft: WorkflowNameDraft

    init(model: WorkflowContainerModel) {
        self.model = model
        _draft = State(initialValue: WorkflowNameDraft(title: model.rawTitle, slug: model.rawSlug))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                WorkflowNameFields(model: model, draft: $draft)
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    model.updateName(title: draft.title, slug: draft.slug)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(minWidth: 360, minHeight: 200)
        .navigationTitle("Workflow Settings")
    }
}

/// The Title field and, below it, the Slug field behind the Workflow's branch prefix — or, once the slug is
/// locked, the worktree's live branch read-only in its place. Shared by Workflow Settings and the "Name
/// this Workflow" sheet.
struct WorkflowNameFields: View {
    let model: WorkflowContainerModel
    @Binding var draft: WorkflowNameDraft

    /// The worktree's branch, read when the Branch row appears, i.e. once the slug is locked.
    @State private var liveBranch: String?

    var body: some View {
        TextField("Title", text: $draft.title, prompt: Text("New Workflow"))
        if model.isSlugLocked {
            LabeledContent("Branch") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(liveBranch ?? "")
                        .textSelection(.enabled)
                    Text("Branch is pushed; rename it in git if needed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .task { liveBranch = model.liveBranchName() }
        } else {
            LabeledContent("Slug") {
                HStack(spacing: 0) {
                    Text("\(model.branchPrefix)/")
                        .foregroundStyle(.secondary)
                    TextField(
                        "Slug",
                        text: $draft.slug,
                        prompt: Text(draft.slugPlaceholder(fallback: shortID(for: model.id)))
                    )
                    .labelsHidden()
                }
            }
        }
    }
}

/// The title and slug as Workflow Settings and the "Name this Workflow" sheet edit them. The slug follows
/// ``slugify(_:)`` of the title as it's typed, until the slug itself is edited.
struct WorkflowNameDraft: Equatable {
    var title: String {
        didSet {
            if slugFollowsTitle { storedSlug = slugify(title) }
        }
    }

    var slug: String {
        get { storedSlug }
        set {
            guard newValue != storedSlug else { return }
            storedSlug = newValue
            slugFollowsTitle = false
        }
    }

    private var storedSlug: String
    private(set) var slugFollowsTitle: Bool

    /// A stored slug that isn't the title's own stays put; an empty one, or one still matching the title,
    /// keeps following it.
    init(title: String, slug: String) {
        self.title = title
        storedSlug = slug
        slugFollowsTitle = slug.isEmpty || slug == slugify(title)
    }

    /// What the empty slug field shows: the slug the title would give, or else `fallback`, the slug of
    /// the branch the Workflow was created on.
    func slugPlaceholder(fallback: String) -> String {
        let derived = slugify(title)
        return derived.isEmpty ? fallback : derived
    }
}
