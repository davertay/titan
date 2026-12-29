import SwiftUI

public struct AppContentView: View {
    @Bindable var model: AppModel

    public init(model: AppModel) {
        self.model = model
    }

    public var body: some View {
        Text("Titan")
            .frame(minWidth: 480, minHeight: 320)
    }
}

#Preview {
    AppContentView(model: AppModel())
}
