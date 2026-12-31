import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing
import WindowData
import WorkflowDatabase

@testable import WorkflowDesigner

@MainActor
@Suite(
  .timeLimit(.minutes(1)),
  .dependencies {
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    try $0.bootstrapDatabase()
    try $0.seedDatabaseForPreviews()
  }
)
struct WorkflowDesignerModelTests {
  @Dependency(\.defaultDatabase)
  var database

  @Test
  func windowIsTitledAfterItsWorkflow() {
    let model = WorkflowDesignerModel(data: DesignerWindowData(workflowID: UUID(6)))
    #expect(model.windowTitle == "🐝 Rate-limit dashboard API")
    #expect(model.windowSubtitle == "#6")
  }

  @Test
  func titleFollowsRenameAndDeletion() async throws {
    let model = WorkflowDesignerModel(data: DesignerWindowData(workflowID: UUID(6)))

    try await database.write { try Workflow.find(UUID(6)).update { $0.title = "Renamed" }.execute($0) }
    try await wait { model.windowTitle == "🐝 Renamed" }

    try await database.write { try Workflow.find(UUID(6)).delete().execute($0) }
    try await wait { model.workflow == nil }
    #expect(model.windowTitle == "Workflow Not Found")
    #expect(model.windowSubtitle == "")
  }

  private func wait(until condition: () -> Bool) async throws {
    while !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
