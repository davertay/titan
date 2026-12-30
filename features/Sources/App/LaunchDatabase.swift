import Dependencies
import PreviewHarness
import WorkflowDatabase

extension DependencyValues {
  /// Opens the on-disk database, or a throwaway one if a preview screen was requested.
  /// Call once at launch, before creating any model that queries it.
  @MainActor
  public mutating func bootstrapDatabaseForLaunch() throws {
    #if DEBUG
      if let screen = PreviewLaunch.requestedScreen(in: PreviewScreen.all) {
        try bootstrapDatabase(for: screen)
        return
      }
    #endif
    try bootstrapDatabase()
  }

  #if DEBUG
    @MainActor
    mutating func bootstrapDatabase(for screen: PreviewScreen) throws {
      try bootstrapThrowawayDatabase()
      try screen.seed(self)
    }
  #endif
}
