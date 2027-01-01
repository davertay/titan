import Store
import SwiftUI

/// A behind-the-scenes run's Session continued interactively, presented as a sheet: the prior run's
/// transcript over a composer, on an engine bound to that Session. Stop ends the running Turn; Done —
/// also bound to Escape — dismisses.
///
/// Every dismissal is disabled while a Turn is in flight. The window toolbar's Stop is unreachable under
/// a sheet, so this sheet's own Stop is the way to end a Turn, and an attended Turn whose question card
/// has left the screen blocks with nobody able to answer it.
public struct SessionChatSheet: View {
    let title: String
    let engine: ChatEngine

    @Environment(\.dismiss) private var dismiss

    public init(title: String, engine: ChatEngine) {
        self.title = title
        self.engine = engine
    }

    public var body: some View {
        NavigationStack {
            ChatView(engine: engine)
                .navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Stop") { engine.cancel() }
                            .disabled(!engine.isRunning)
                            .help("Stop the agent's Turn")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        TranscriptViewerButton(title: title, engine: engine)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                            .disabled(engine.hasTurnInFlight)
                    }
                }
        }
        .frame(minWidth: 560, minHeight: 420)
        .interactiveDismissDisabled(engine.hasTurnInFlight)
    }
}

/// A Session as the Open Session sheet shows it — an Execute Issue's or a Validate Persona's: the engine
/// driving it and the sheet's title.
public struct OpenSession: Identifiable {
    public let id: Session.ID
    public let title: String
    public let engine: ChatEngine

    public init(id: Session.ID, title: String, engine: ChatEngine) {
        self.id = id
        self.title = title
        self.engine = engine
    }
}

/// The inspector's "Open Session" button, shared by Execute and Validate. Disabled, showing
/// `unavailableHelp`, while `isEnabled` is false; the caller opens the Session in `action`.
public struct OpenSessionButton: View {
    let isEnabled: Bool
    let availableHelp: String
    let unavailableHelp: String
    let action: () -> Void

    public init(isEnabled: Bool, availableHelp: String, unavailableHelp: String, action: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.availableHelp = availableHelp
        self.unavailableHelp = unavailableHelp
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Label("Open Session", systemImage: "bubble.left.and.text.bubble.right")
        }
        .disabled(!isEnabled)
        .help(isEnabled ? availableHelp : unavailableHelp)
    }
}

extension View {
    /// Presents `openSession` in a `SessionChatSheet` while it is non-nil. A dismissal calls `onDismiss`,
    /// which owns clearing `openSession` — or refusing to, while a Turn is in flight.
    public func sessionChatSheet(_ openSession: OpenSession?, onDismiss: @escaping () -> Void) -> some View {
        sheet(
            item: Binding(
                get: { openSession },
                set: { if $0 == nil { onDismiss() } }
            )
        ) { openSession in
            SessionChatSheet(title: openSession.title, engine: openSession.engine)
        }
    }
}
