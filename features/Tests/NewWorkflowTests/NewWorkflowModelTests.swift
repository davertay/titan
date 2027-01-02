import Dependencies
import DependenciesTestSupport
import Design
import DraftForm
import Foundation
import SQLiteData
import Testing
import WindowData
import WorkflowDatabase

@testable import NewWorkflow

@MainActor
@Suite(
  .dependencies {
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
  func draftsStartWithTheRepoOfTheNewestWorkflow() throws {
    #expect(makeModel().draft.repoID == UUID(-1))
    try insertWorkflows(emojis: ["🦊"], repoID: UUID(-2))
    #expect(makeModel().draft.repoID == UUID(-2))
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
  }

  @Test
  func draftsAvoidTheEmojiOfUnfinishedWorkflows() throws {
    try insertWorkflows(emojis: EmojiSet.workflows.all.filter { $0 != "🦊" })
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
    #expect(model.chosenLabels.isEmpty)

    model.labelTapped("sync")
    model.labelTapped("Billing")
    #expect(model.chosenLabels == ["Billing", "sync"])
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
  func nothingIsChosenWhenThereAreNoOptions() {
    let draft = makeModel().draft
    #expect(draft.baseBranch == nil)
    #expect(draft.agent.title == nil)
  }

  @Test
  func draftsStartWithTheFirstOptionsAndCanGoBackToThem() {
    let options = DraftOptions(branches: ["main", "next"], agent: AgentOptions(models: ["a", "b"], efforts: ["low", "high"]))
    let model = NewWorkflowModel(data: NewWorkflowWindowData(id: UUID(1)), options: options)
    #expect(model.draft.baseBranch == "main")
    #expect(model.draft.agent.title == "a, low")
    model.draft.agent = AgentSettings(model: "b", effort: "high")
    model.resetAgentTapped()
    #expect(model.draft.agent.title == "a, low")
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

  private func insertWorkflows(emojis: [String], repoID: Repo.ID = UUID(-1)) throws {
    try database.write { db in
      for (index, emoji) in emojis.enumerated() {
        let workflow = Workflow(
          id: UUID(index),
          number: index + 1,
          emoji: emoji,
          title: "",
          repoID: repoID,
          status: .running,
          phase: .design,
          nowLine: "",
          spend: 0,
          turns: 0,
          host: "",
          updatedAt: Date(timeIntervalSince1970: 0)
        )
        try Workflow.insert { workflow }.execute(db)
      }
    }
  }
}
