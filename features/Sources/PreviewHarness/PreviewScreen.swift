#if DEBUG
  import Dependencies
  import SwiftUI

  /// A screen the app can open directly at launch, bypassing normal navigation.
  public struct PreviewScreen: Identifiable {
    public let id: String
    /// Runs once at launch, after an empty throwaway database is opened.
    public let seed: @MainActor (DependencyValues) throws -> Void
    let content: @MainActor () -> AnyView

    /// `seed` fills the database. `content` creates the models, and can run more than once.
    public init(
      _ id: String,
      seed: @escaping @MainActor (DependencyValues) throws -> Void = { _ in },
      @ViewBuilder content: @escaping @MainActor () -> some View
    ) {
      self.id = id
      self.seed = seed
      self.content = { AnyView(content()) }
    }
  }
#endif
