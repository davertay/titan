import Design
import DraftForm
import SwiftUI

struct NewCampaignView: View {
  @Bindable
  var model: NewCampaignModel

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 11) {
        DraftEmojiButton(model: model)
        Text("New Campaign")
          .font(.system(size: 18, weight: .bold))
      }
      if let origin = model.draft.origin {
        OriginWorkflowView(
          origin: origin,
          outcome: Binding {
            origin.outcome
          } set: {
            model.draft.origin?.outcome = $0
          }
        ) {
          model.removeOriginTapped()
        }
      }
      DraftDetailsView(
        model: model,
        title: "What’s the big idea?",
        placeholder: "As rough as you like. Ramble, paste in your notes, or leave it blank and start by talking."
      )
      FieldView("Repos it might touch", isOptional: true) { ReposField(model: model) }
      HStack(alignment: .top, spacing: 14) {
        FieldView("Labels") { LabelsField(model: model) }
        FieldView("Model and effort") { AgentField(model: model) }
      }
      Divider()
      DraftFooterView(model: model)
    }
    .padding(22)
    .frame(
      minWidth: 560,
      idealWidth: 600,
      maxWidth: 800,
      minHeight: model.draft.origin == nil ? 520 : 680,
      maxHeight: 900
    )
    .draftWindow(title: "New Campaign", model: model)
  }
}

#if DEBUG
  /// The New Campaign window in each state from its mockup.
  public struct NewCampaignPreviewView: View {
    public enum Example: String, CaseIterable, Sendable {
      case blank
      case filledIn = "filled-in"
      case fromNotes = "from-notes"
      case outgrewWorkflow = "outgrew-workflow"
      case brandNew = "brand-new"
    }

    private let model: NewCampaignModel

    public init(_ example: Example) {
      model = NewCampaignModel()
      model.draft.emoji = "🏔️"
      switch example {
      case .blank:
        break
      case .filledIn:
        model.draft.details = """
          Field notes is a single-person app. I want a whole survey team to work out of the same notebook, with the office watching along.

          I haven’t worked out what that means yet. Offline has to keep working, and I don’t want to end up building Google Docs.
          """
        model.draft.repoNames = ["field-app", "field-server", "field-web"]
        model.draft.labels = ["sync"]
      case .fromNotes:
        model.draft.details =
          "I’ve been collecting thoughts on this for weeks. Start from these, but don’t treat them as decided."
        model.draft.attachments = ["plugin-ideas.md", "whiteboard.jpg", "call-with-sam.txt"].map { URL(filePath: "/tmp/\($0)") }
        model.draft.repoNames = ["hercules"]
      case .outgrewWorkflow:
        model.draft.origin = OriginWorkflow(
          number: 3,
          title: "Offline sync for field notes",
          scope: "offline sync",
          decisions: 6
        )
        model.draft.details =
          "The whole crew should see each other’s notes, and the office should be able to look in too. That needs teams, a way to invite people, and probably billing."
        model.draft.repoNames = ["field-app", "field-server", "ledger-api"]
        model.draft.labels = ["sync"]
      case .brandNew:
        model.draft.emoji = "🛰️"
        model.draft.details =
          "A weather station you can leave on a mountain for a year. There’s no code yet, and I don’t know how many pieces it needs."
      }
    }

    public var body: some View {
      NewCampaignView(model: model)
    }
  }

  #Preview("Blank") {
    NewCampaignPreviewView(.blank)
  }

  #Preview("Filled in") {
    NewCampaignPreviewView(.filledIn)
  }

  #Preview("From notes") {
    NewCampaignPreviewView(.fromNotes)
  }

  #Preview("Outgrew a Workflow") {
    NewCampaignPreviewView(.outgrewWorkflow)
  }

  #Preview("Brand-new product") {
    NewCampaignPreviewView(.brandNew)
  }

  #Preview("Dark") {
    NewCampaignPreviewView(.outgrewWorkflow)
      .preferredColorScheme(.dark)
  }
#endif
