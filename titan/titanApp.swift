import App
import SwiftUI

@main
struct titanApp: App {
    @State var model = AppModel()

    var body: some Scene {
        WindowGroup {
            AppContentView(model: model)
        }
    }
}
