import AppKit
import PullRequests
import SwiftUI
import UISupport

/// The strip across the top of a Workflow's content that shows its pull request, on every Phase, once
/// Validate has opened one: its status icon, then its URL, to the right.
struct PullRequestHeader: View {
    let url: URL
    /// `nil` while the status is unknown.
    let status: PullRequestStatus?

    var body: some View {
        HStack(spacing: 6) {
            Spacer()
            PullRequestStatusIcon(status: status)
            Link(url.absoluteString, destination: url)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Open the pull request in your browser")
                .contextMenu {
                    Button("Copy URL") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    }
                }
        }
        .pullRequestHeaderStrip()
    }
}

/// The pull request's state and CI checks as one icon, spelled out in its tooltip. Unknown — before the
/// first fetch, or after one fails — is a neutral question mark.
struct PullRequestStatusIcon: View {
    let status: PullRequestStatus?

    var body: some View {
        Image(systemName: systemImage)
            .foregroundStyle(tint)
            .help(description)
            .accessibilityLabel(description)
    }

    private var systemImage: String {
        switch status {
        case .checksRunning: "clock.fill"
        case .passing: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        case .merged: "arrow.triangle.merge"
        case .closed: "minus.circle.fill"
        case nil: "questionmark.circle"
        }
    }

    private var tint: Color {
        switch status {
        case .checksRunning: .orange
        case .passing: .green
        case .failing: .red
        case .merged: .purple
        case .closed, nil: .secondary
        }
    }

    var description: String {
        switch status {
        case .checksRunning: "Open — checks are running"
        case .passing: "Open — checks are passing, or none are configured"
        case .failing: "Open — checks are failing"
        case .merged: "Merged"
        case .closed: "Closed without merging"
        case nil: "Pull request status unknown"
        }
    }
}

/// The same strip on Validate, before a pull request is stored, when it can't be opened from the app:
/// why not, and that the pull request will be made in the browser instead. Clicking it opens the GitHub
/// settings.
struct PullRequestWarningHeader: View {
    let problem: String
    @Environment(\.openSettingsTab) private var openSettingsTab

    var body: some View {
        HStack(spacing: 6) {
            Spacer()
            Button {
                openSettingsTab(.gitHub)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(problem)
                    Text("The pull request will be created manually in the browser.")
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .help("Open the GitHub settings")
        }
        .pullRequestHeaderStrip()
    }
}

private extension View {
    func pullRequestHeaderStrip() -> some View {
        font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
    }
}

#Preview {
    VStack(spacing: 0) {
        ForEach(
            [nil, .checksRunning, .passing, .failing, .merged, .closed] as [PullRequestStatus?],
            id: \.self
        ) { status in
            PullRequestHeader(url: URL(string: "https://github.com/acme/widgets/pull/42")!, status: status)
        }
    }
    .frame(width: 600)
}

#Preview("Warning") {
    PullRequestWarningHeader(problem: "The GitHub CLI (gh) isn't logged in to GitHub.")
        .frame(width: 800)
}
