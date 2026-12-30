import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import WorkflowDatabase

@Suite(
  .dependencies {
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    try $0.bootstrapThrowawayDatabase()
    try $0.seedDatabaseForPreviews()
  }
)
struct SampleDataTests {
  @Dependency(\.defaultDatabase)
  var database

  @Test
  func seedsEveryPrototypeWorkflow() throws {
    let workflows = try database.read { try Workflow.order(by: \.number).fetchAll($0) }
    #expect(workflows.map(\.number) == Array(1...20))
    #expect(Set(workflows.map(\.status.name)) == Set(Workflow.Status.Name.allCases))
  }

  @Test
  func throwawayDatabaseIsInMemory() {
    #expect(database is DatabaseQueue)
    #expect(database.path == ":memory:")
  }
}
