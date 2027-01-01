import SwiftUI

/// A screen pushed onto the list of profiles, under a control that goes back to it. The Settings
/// window's toolbar holds its tabs, so the back control is part of the screen.
struct AgentSettingsScreenContainer<Content: View>: View {
    let title: String
    let model: AgentSettingsModel
    @ViewBuilder let content: Content

    var body: some View {
        // The header sits in the content's top safe area, so a scrolling Form starts below it and scrolls
        // under it behind the system's scroll edge effect, rather than butting straight up against it.
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack {
                    Button {
                        model.screens.removeAll()
                    } label: {
                        Label("Agents", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Text(title)
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top])
                .padding(.bottom, 8)
            }
        .navigationBarBackButtonHidden()
    }
}
