import Chat
import SwiftUI
import UISupport
import Worktree

public struct DesignView: View {
    @Bindable var model: DesignModel

    public init(model: DesignModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            if model.isIntake {
                IntakeView()
            } else {
                ChatTranscript(engine: model.engine)
            }
            if let savedURL = model.summarySavedURL {
                Divider()
                ArtifactSavedBanner(title: "Design summary saved", url: savedURL) {
                    ArtifactWindowData(url: savedURL, kind: .designSummary, workflowName: model.workflowName())
                }
            }
            if model.baseFreshness != .hidden {
                Divider()
                BaseLagBanner(freshness: model.baseFreshness) {
                    Task { await model.updateToBase() }
                } dismiss: {
                    model.dismissBaseFreshness()
                }
            }
            Divider()
            ChatComposer(engine: model.engine)
        }
        .frame(minWidth: 500, minHeight: 400)
        .task {
            await model.checkBaseFreshness()
        }
        .toolbar {
            if model.isGenerateSummaryAvailable {
                ToolbarItem(placement: .primaryAction) {
                    Button("Generate Design Summary", systemImage: "richtext.page") {
                        model.generateSummary()
                    }
                    .disabled(model.engine.isComposerLocked)
                    .help("Produce the design summary artifact")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                TranscriptViewerButton(title: "Design", engine: model.engine)
            }
        }
    }
}

/// Warns that the worktree trails `origin/<base>`, sitting above the composer so it explains why Send is
/// held. A failed update swaps the warning for git's error, keeping Update to retry.
private struct BaseLagBanner: View {
    let freshness: BaseFreshness
    let update: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout.weight(.medium))
                .lineLimit(3)
                .textSelection(.enabled)
                .help(message)
            Spacer()
            Button(action: update) {
                if isUpdating {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Update")
                }
            }
            .disabled(isUpdating)
            Button("Dismiss", action: dismiss)
                .disabled(isUpdating)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isUpdating: Bool {
        if case .updating = freshness { true } else { false }
    }

    private var message: String {
        switch freshness {
        case .hidden:
            ""
        case .behind(let lag), .updating(let lag):
            "This worktree is \(lag.behind == 1 ? "1 commit" : "\(lag.behind) commits") behind origin/\(lag.base)."
        case .failed(_, let message):
            message
        }
    }
}

private struct IntakeView: View {
    var body: some View {
        VStack {
            Spacer()
            Text("What are we building today?")
                .font(.title)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
