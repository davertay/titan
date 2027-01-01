import CustomDump
import Dependencies
import DependenciesTestSupport
import Design
import Foundation
import SQLiteData
import Testing
import WindowData
import WorkflowDatabase

@testable import NewWorkflow

@MainActor
@Suite(
  .dependencies {
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    $0.uuid = .incrementing
    $0.withRandomNumberGenerator = WithRandomNumberGenerator(SystemRandomNumberGenerator())
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
      try db.seed {
        Repo(id: UUID(-1), name: "docs")
        Repo(id: UUID(-2), name: "ledger")
      }
    }
  }
)
struct NewWorkflowModelTests {
  @Dependency(\.defaultDatabase)
  var database

  @Test
  func startCreatesTheWorkflowAndOpensItsDesigner() throws {
    let model = makeModel(kind: .bug)
    model.draft.emoji = "🧩"
    model.draft.details = "\n  Fix the export  \nIt drops rows."
    model.draft.repoID = UUID(-2)
    model.draft.labels = ["p1", "billing"]
    #expect(try workflows().isEmpty)

    let opened = start(model)

    let workflow = try #require(try workflows().first)
    #expect(opened == [DesignerWindowData(workflowID: workflow.id)])
    expectNoDifference(
      workflow,
      Workflow(
        id: workflow.id,
        number: 1,
        emoji: "🧩",
        title: "Fix the export",
        repoID: UUID(-2),
        kind: .bug,
        status: .running,
        phase: .design,
        nowLine: "Designing: waiting for the agent",
        spend: 0,
        turns: 0,
        host: "Laptop",
        updatedAt: Date(timeIntervalSince1970: 1_234_567_890)
      )
    )
    let labels = try database.read { try WorkflowLabel.order(by: \.label).fetchAll($0) }
    #expect(labels.map(\.label) == ["billing", "p1"])
    #expect(labels.allSatisfy { $0.workflowID == workflow.id })
  }

  @Test
  func startingTwiceCreatesOneWorkflow() throws {
    let model = makeModel()
    #expect(start(model).count == 1)
    #expect(start(model).isEmpty)
    #expect(try workflows().count == 1)
  }

  @Test
  func eachDraftGetsTheNextNumberAndTheLastRepo() throws {
    let first = makeModel()
    #expect(first.draft.repoID == UUID(-1))
    first.draft.repoID = UUID(-2)
    _ = start(first)

    let second = makeModel()
    #expect(second.draft.repoID == UUID(-2))
    _ = start(second)
    #expect(try workflows().map(\.number) == [1, 2])
    #expect(try workflows().map(\.title) == ["Untitled", "Untitled"])
  }

  @Test
  func cannotStartWithoutARepo() throws {
    try database.write { try Repo.delete().execute($0) }
    let model = makeModel()
    #expect(!model.canStart)
    #expect(start(model).isEmpty)
    #expect(try workflows().isEmpty)
  }

  @Test
  func closingAsksOnlyWhenThereIsSomethingToLose() {
    let model = makeModel(kind: .feature)
    #expect(!model.shouldConfirmClose)
    model.draft.details = " \n"
    #expect(!model.shouldConfirmClose)
    model.draft.details = "Share a note"
    #expect(model.shouldConfirmClose)
    #expect(model.windowSubtitle == "Share a note")
    _ = start(model)
    #expect(!model.shouldConfirmClose)
  }

  @Test
  func draftsAvoidTheEmojiOfUnfinishedWorkflows() throws {
    for emoji in EmojiSet.all where emoji != "🦊" {
      let model = makeModel()
      model.draft.emoji = emoji
      _ = start(model)
    }
    #expect(makeModel().draft.emoji == "🦊")

    try database.write { db in
      try Workflow.where { $0.emoji.eq("🐙") }.update { $0.status = .done }.execute(db)
    }
    let model = makeModel()
    model.draft.emoji = "🦊"
    model.emojiTapped()
    #expect(model.draft.emoji == "🐙")
    #expect(!model.isShowingEmojis)
  }

  @Test
  func longPressOpensThePickerWithoutChangingTheEmoji() {
    let model = makeModel()
    model.draft.emoji = "🦊"
    model.emojiLongPressed()
    model.emojiTapped()
    #expect(model.draft.emoji == "🦊")
    #expect(model.isShowingEmojis)
  }

  @Test
  func pickingAnEmojiClosesThePicker() {
    let model = makeModel()
    model.emojiLongPressed()
    model.shuffleEmojiTapped()
    #expect(model.isShowingEmojis)
    model.emojiPicked("🦖")
    #expect(model.draft.emoji == "🦖")
    #expect(!model.isShowingEmojis)
  }

  @Test
  func labelsCanBeFoundAddedAndRemoved() {
    let model = makeModel()
    model.labelSearch = " sync "
    #expect(model.newLabel == "sync")
    model.labelSearchSubmitted()
    #expect(model.draft.labels == ["sync"])
    #expect(model.labelSearch == "")

    model.labelSearch = "SYNC"
    #expect(model.newLabel == nil)
    #expect(model.matchingLabels == ["sync"])
    model.labelTapped("sync")
    #expect(model.labelsTitle == "None")
  }

  @Test
  func submittingALabelSearchPrefersTheExactMatch() {
    let model = makeModel()
    model.draft.labels = ["build", "ui"]
    model.labelSearch = "UI"
    model.labelSearchSubmitted()
    #expect(model.draft.labels == ["build"])
  }

  @Test
  func attachmentsAreAddedOnce() {
    let model = makeModel()
    let file = URL(filePath: "/tmp/notes.md")
    model.attachmentsChosen(.success([file]))
    model.attachmentsChosen(.success([file]))
    #expect(model.draft.attachments == [file])
    model.removeAttachmentTapped(file)
    #expect(model.draft.attachments.isEmpty)
  }

  private func makeModel(kind: Workflow.Kind? = nil) -> NewWorkflowModel {
    NewWorkflowModel(data: NewWorkflowWindowData(id: UUID(-100), kind: kind))
  }

  private func start(_ model: NewWorkflowModel) -> [DesignerWindowData] {
    var opened: [DesignerWindowData] = []
    var dismissals = 0
    model.startButtonTapped {
      opened.append($0)
    } dismiss: {
      dismissals += 1
    }
    #expect(dismissals == opened.count)
    return opened
  }

  private func workflows() throws -> [Workflow] {
    try database.read { try Workflow.order(by: \.number).fetchAll($0) }
  }
}
