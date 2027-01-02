import Design
import SwiftUI

struct OriginWorkflowView: View {
  let origin: OriginWorkflow
  @Binding
  var outcome: OriginWorkflow.Outcome
  let onRemoveTapped: () -> Void

  private let shape = RoundedRectangle(cornerRadius: 10, style: .circular)

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text("Picks up from Workflow #\(String(origin.number)), \(origin.title)")
          .fontWeight(.semibold)
        Spacer()
        Button("Remove", action: onRemoveTapped)
          .buttonStyle(.plain)
          .fontWeight(.medium)
          .foregroundStyle(Palette.link)
      }
      Text(
        "Brings its Design summary and \(origin.decisions) decisions. The text below is the agent’s draft, so change anything."
      )
      .foregroundStyle(Palette.mute)
      .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 5) {
        Text("What happens to #\(String(origin.number))?")
          .fontWeight(.semibold)
          .accessibilityHidden(true)
        Picker("What happens to #\(String(origin.number))?", selection: $outcome) {
          Text("It carries on with \(origin.scope)").tag(OriginWorkflow.Outcome.carriesOn)
          Text("Park it, and move everything here").tag(OriginWorkflow.Outcome.parked)
        }
        .labelsHidden()
        .controlSize(.large)
        .frame(maxWidth: 360, alignment: .leading)
      }
    }
    .font(.system(size: 13))
    .padding(12)
    .background(Palette.needsYou.mixed(0.06, over: Palette.panel), in: shape)
    .overlay {
      shape.strokeBorder(Palette.needsYou.mixed(0.4, over: Palette.line))
    }
  }
}
