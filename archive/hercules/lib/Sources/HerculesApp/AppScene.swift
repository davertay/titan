import AppSettings
import SwiftUI
import TestChat
import UISupport
import WorkflowContainer

public struct AppScene: Scene {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some Scene {
        Window("Hercules", id: "launcher") {
            if let target = PreviewTarget.fromEnvironment() {
                PreviewHarnessEscapeHatch(target: target)
            } else {
                AppLaunchView(model: model)
            }
        }

        WorkflowContainerScene(registry: model.openWorkflows)

        TestChatScene(isEnabled: model.testChatEnabled)

        ArtifactWindowScene()

        Settings {
            SettingsView()
        }
        // Settings windows default to `.contentSize`, which fixes the window to its content's size. Let it
        // grow from the content's minimum instead.
        .windowResizability(.contentMinSize)
        .defaultSize(width: 640, height: 600)
    }
}
