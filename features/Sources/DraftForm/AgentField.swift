import SwiftUI

public struct AgentField<Model: DraftFormModel>: View {
  @Bindable
  private var model: Model

  public init(model: Model) {
    self.model = model
  }

  public var body: some View {
    Menu(title) {
      Picker("Model", selection: $model.draft.agent.model) {
        ForEach(model.agentOptions.models, id: \.self) { Text($0).tag(String?.some($0)) }
      }
      Picker("Effort", selection: $model.draft.agent.effort) {
        ForEach(model.agentOptions.efforts, id: \.self) { Text($0).tag(String?.some($0)) }
      }
      Divider()
      Button("Use the Default") {
        model.resetAgentTapped()
      }
      .disabled(model.draft.agent == model.agentOptions.defaultAgent)
    }
    .pickerStyle(.inline)
    .disabled(model.agentOptions.models.isEmpty && model.agentOptions.efforts.isEmpty)
    .accessibilityLabel("Model and effort")
    .accessibilityValue(title)
  }

  private var title: String { model.draft.agent.title ?? "Not available yet" }
}
