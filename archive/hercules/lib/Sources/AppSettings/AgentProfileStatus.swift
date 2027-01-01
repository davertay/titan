import Agent
import SwiftUI

/// An Agent profile's connection status: connecting, Connected with the number of models it found, or
/// Disconnected with the reason when one is known.
struct AgentProfileStatus: View {
    let profile: AgentProfile
    let connect: ProfileConnect?

    var body: some View {
        if connect == .running {
            ProgressView()
                .controlSize(.small)
        } else {
            switch profile.connection {
            case .connected(let models, _):
                Label(
                    "Connected · \(models.choices.count == 1 ? "1 model" : "\(models.choices.count) models")",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
            case .disconnected(let reason):
                Label(
                    reason.map { "Disconnected · \($0.title)" } ?? "Disconnected",
                    systemImage: "bolt.horizontal.circle"
                )
                .foregroundStyle(.secondary)
            }
        }
    }
}
