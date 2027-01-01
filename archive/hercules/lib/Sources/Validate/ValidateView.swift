import Chat
import DAGGraphUI
import UISupport
import Store
import SwiftUI

/// The Validate Phase surface: one card per review Persona (built on `PulsingNodeView`) plus a per-Persona
/// inspector, mirroring Execute's master-detail layout. Reviews are started manually and none is required;
/// a card holds the latest Summary and stays re-runnable.
public struct ValidateView: View {
    @Bindable var model: ValidateModel
    @Environment(\.openURL) private var openURL
    @Environment(\.appearsActive) private var appearsActive

    public init(model: ValidateModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            if let message = model.worktreeMessage {
                ContentUnavailableView {
                    Label("Worktree missing", systemImage: "externaldrive.badge.xmark")
                } description: {
                    Text(message)
                }
            } else {
                MasterDetailSplit(
                    masterIdealWidth: PersonaBoard.idealContentWidth(personaCount: ReviewPersona.allCases.count)
                ) {
                    PersonaBoard(model: model)
                } detail: {
                    ReviewInspector(
                        persona: model.selectedPersona,
                        review: model.selectedReview,
                        transcriptDatabase: model.transcriptDatabase,
                        canOpenSession: model.selectedPersona.map { model.canOpenSession(for: $0) } ?? false,
                        onOpenSession: { model.openSession(for: $0) }
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 700, minHeight: 400)
        .task { await model.refresh() }
        .task { await model.checkRepository() }
        .sessionChatSheet(model.openSession) { model.closeSession() }
        // The header's warning sends the user to Settings in another window; coming back re-checks. A
        // commit made outside the app meanwhile enables Update pull request.
        .onChange(of: appearsActive) { _, isActive in
            guard isActive else { return }
            Task {
                await model.recheckRepositoryIfNotUsable()
                await model.refreshPushState()
            }
        }
        .overlay(alignment: .bottom) {
            if let confirmation = model.pullRequestConfirmation {
                TransientToast(message: confirmation, systemImage: "checkmark.circle.fill", tint: .green)
                    .task {
                        try? await Task.sleep(for: .seconds(4))
                        model.dismissPullRequestConfirmation()
                    }
            }
        }
        .alert(
            "Couldn't open the pull request",
            isPresented: Binding(
                get: { model.pullRequestError != nil },
                set: { if !$0 { model.pullRequestError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.pullRequestError ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task {
                        if let url = await model.openPullRequest() {
                            openURL(url)
                        }
                    }
                } label: {
                    if model.isOpeningPullRequest {
                        ProgressView().controlSize(.small)
                        Text(model.pullRequestButtonTitle)
                    } else {
                        Label(model.pullRequestButtonTitle, systemImage: "arrow.triangle.pull")
                    }
                }
                .disabled(!model.canOpenPullRequest)
                .help(model.pullRequestButtonHelp)
            }
        }
    }
}
