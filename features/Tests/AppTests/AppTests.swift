import Dependencies
import DependenciesTestSupport
import PreviewHarness
import SQLiteData
import Testing
import WorkflowDatabase

@testable import App

@MainActor
@Suite
struct PreviewScreenTests {
  @Test
  func idsAreUnique() {
    let ids = PreviewScreen.all.map(\.id)
    #expect(Set(ids).count == ids.count)
  }

  @Test(arguments: [("dashboard", false), ("dashboard-empty", true)])
  func dashboardScreensUseThrowawayDatabase(id: String, isEmpty: Bool) throws {
    let screen = try #require(PreviewScreen.all.first { $0.id == id })
    try withDependencies {
      try $0.bootstrapDatabase(for: screen)
    } operation: {
      @Dependency(\.defaultDatabase)
      var database
      #expect(database.path == ":memory:")
      let count = try database.read { try Workflow.fetchCount($0) }
      #expect((count == 0) == isEmpty)
    }
  }
}
