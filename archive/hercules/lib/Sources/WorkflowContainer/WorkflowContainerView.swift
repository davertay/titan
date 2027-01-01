import AppKit
import Allocate
import Design
import Execute
import UISupport
import SwiftUI
import Validate

public struct WorkflowContainerView: View {
    let model: WorkflowContainerModel
    @State private var selectedPhase: Phase? = .design
    @State private var showingSettings = false
    @State private var isConfirmingDestroy = false
    @State private var isWindowVisible = false
    @Environment(\.dismiss) private var dismiss

    public init(model: WorkflowContainerModel) {
        self.model = model
    }

    public var body: some View {
        NavigationSplitView {
            List(Phase.allCases, selection: $selectedPhase) { phase in
                PhaseSidebarRow(phase: phase, isUnlocked: model.isUnlocked(phase))
            }
        } detail: {
            phaseDetail
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let url = model.pullRequestURL {
                        PullRequestHeader(url: url, status: model.pullRequestStatus)
                    } else if let problem = model.pullRequestWarning(phase: selectedPhase) {
                        PullRequestWarningHeader(problem: problem)
                    }
                }
                .navigationTitle(model.title)
                .navigationSubtitle(model.subtitle(phase: selectedPhase))
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    showingSettings = true
                } label: {
                    Label("Workflow Settings", systemImage: "gearshape")
                }
                .help("Workflow Settings")
            }
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    model.stopAll()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                // Always visible; enabled only while the Workflow is busy. Stop and Destroy are mutually
                // exclusive, so their greyed states read as the Workflow's busy/idle status at a glance.
                .disabled(!model.isRunning)
                .help("Stop every running agent across all Phases — enabled only while the Workflow is busy")
            }
            ToolbarItem(placement: .destructiveAction) {
                Button(role: .destructive) {
                    isConfirmingDestroy = true
                } label: {
                    Label("Destroy Workflow", systemImage: "trash")
                }
                // Always visible, but only while the whole Workflow is quiescent — destroying mid-run would
                // pull the rug from under a live agent.
                .disabled(!model.isIdle)
                .help("Permanently remove this Workflow — enabled only while it's idle")
            }
        }
        .background(WindowVisibilityReader(isVisible: $isWindowVisible))
        // Polls only while the window is on screen. A new push restarts the poll, so an "Update pull
        // request" push refreshes the status at once.
        .task(id: PullRequestPoll(
            url: model.pullRequestURL, pushedCommit: model.pushedCommit, isWindowVisible: isWindowVisible
        )) {
            guard isWindowVisible else { return }
            await model.pollPullRequestStatus()
        }
        .destroyWorkflowConfirmationDialog(isPresented: $isConfirmingDestroy, action: destroy)
        .overlay(alignment: .bottom) {
            if let notice = model.cleanupNotice {
                TransientToast(message: notice, systemImage: "exclamationmark.triangle.fill", tint: .yellow)
            }
        }
        .sheet(isPresented: $showingSettings) {
            WorkflowSettingsView(model: model)
        }
        .sheet(item: nameSuggestion) { suggestion in
            NameWorkflowView(model: model, suggestion: suggestion)
        }
    }

    /// Presents the "Name this Workflow" sheet while the Design agent's suggestion is pending; dismissing
    /// the sheet any other way than its buttons declines it.
    private var nameSuggestion: Binding<WorkflowNameSuggestion?> {
        Binding(
            get: { model.nameSuggestion },
            set: { if $0 == nil { model.keepCurrentName() } }
        )
    }

    @ViewBuilder
    private var phaseDetail: some View {
        switch selectedPhase {
        case .some(let phase) where !model.isUnlocked(phase):
            PhasePlaceholderView(phase: phase, isUnlocked: false, predecessor: phase.predecessor)
        case .design:
            if let designModel = model.designModel {
                DesignView(model: designModel)
            } else {
                ContentUnavailableView(
                    "Workflow store unavailable",
                    systemImage: "exclamationmark.triangle"
                )
            }
        case .allocate:
            if let allocateModel = model.allocateModel {
                AllocateView(model: allocateModel)
            } else {
                ContentUnavailableView(
                    "Workflow store unavailable",
                    systemImage: "exclamationmark.triangle"
                )
            }
        case .execute:
            if let executeModel = model.executeModel {
                ExecuteView(model: executeModel)
            } else {
                ContentUnavailableView(
                    "Workflow store unavailable",
                    systemImage: "exclamationmark.triangle"
                )
            }
        case .validate:
            if let validateModel = model.validateModel {
                ValidateView(model: validateModel)
            } else {
                ContentUnavailableView(
                    "Workflow store unavailable",
                    systemImage: "exclamationmark.triangle"
                )
            }
        case .some(let phase):
            PhasePlaceholderView(phase: phase, isUnlocked: true, predecessor: phase.predecessor)
        case .none:
            ContentUnavailableView("Select a Phase", systemImage: "sidebar.left")
        }
    }

    /// Tears down the Workflow and closes the window. A clean teardown closes immediately; a git-cleanup
    /// failure first surfaces a brief non-blocking notice — the removal is done regardless — then closes.
    private func destroy() {
        if model.destroy() {
            dismiss()
        } else {
            Task {
                try? await Task.sleep(for: .seconds(4))
                dismiss()
            }
        }
    }
}

/// What the pull request status poll restarts on.
private struct PullRequestPoll: Equatable {
    var url: URL?
    var pushedCommit: String?
    var isWindowVisible: Bool
}

/// Reports whether the window hosting it is on screen, as AppKit's occlusion state says: not when it is
/// minimized, hidden with the app, or covered by other windows.
private struct WindowVisibilityReader: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = { isVisible = $0 }
        return view
    }

    func updateNSView(_ nsView: VisibilityView, context: Context) {
        nsView.onChange = { isVisible = $0 }
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            guard let newWindow else { return }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(occlusionStateDidChange),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: newWindow
            )
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Off the SwiftUI update that put the view in its window.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        @objc private func occlusionStateDidChange(_ notification: Notification) {
            report()
        }

        private func report() {
            onChange?(window?.occlusionState.contains(.visible) == true)
        }
    }
}

struct PhaseSidebarRow: View {
    let phase: Phase
    let isUnlocked: Bool

    var body: some View {
        HStack {
            Text(phase.title)
            if !isUnlocked {
                Spacer()
                Image(systemName: "lock.fill")
                    .font(.caption)
            }
        }
        .foregroundStyle(isUnlocked ? .primary : .secondary)
    }
}

/// Detail view for a Phase with no real view yet.
struct PhasePlaceholderView: View {
    let phase: Phase
    let isUnlocked: Bool
    /// The Phase that gates this one, used for the locked-state copy.
    var predecessor: Phase?

    var body: some View {
        ContentUnavailableView {
            Label(phase.title, systemImage: isUnlocked ? "hammer" : "lock")
        } description: {
            Text(description)
        }
    }

    private var description: String {
        if isUnlocked {
            "The \(phase.title) Phase isn't built yet."
        } else if let predecessor {
            "The \(phase.title) Phase unlocks once the \(predecessor.title) Phase is complete."
        } else {
            "The \(phase.title) Phase isn't available yet."
        }
    }
}

#Preview {
    WorkflowContainerView(
        model: WorkflowContainerModel(
            data: WorkflowWindowData(
                id: UUID(),
                directory: URL(fileURLWithPath: "/tmp/workflow"),
                repoPath: "/path/to/repo"
            )
        )
    )
}
