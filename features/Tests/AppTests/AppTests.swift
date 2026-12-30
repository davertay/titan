import PreviewHarness
import Testing

@testable import App

@MainActor
@Test
func example() async throws {
  // Placeholder until AppModel has some behaviour to test.
  _ = AppModel()
}

@MainActor
@Test
func previewScreenIDsAreUnique() {
  let ids = PreviewScreen.all.map(\.id)
  #expect(Set(ids).count == ids.count)
}
