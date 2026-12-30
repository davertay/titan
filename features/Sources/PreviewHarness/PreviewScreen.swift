#if DEBUG
  import SwiftUI

  /// A screen the app can open directly at launch, bypassing normal navigation.
  public struct PreviewScreen: Identifiable {
    public let id: String
    let content: @MainActor () -> AnyView

    /// `content` is where models are created and seeded with test data.
    public init(_ id: String, @ViewBuilder content: @escaping @MainActor () -> some View) {
      self.id = id
      self.content = { AnyView(content()) }
    }
  }
#endif
