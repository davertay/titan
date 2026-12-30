import Design
import SwiftUI
import WorkflowDatabase

extension Workflow.Status.Name {
  public var color: Color {
    switch self {
    case .needsYou: Palette.needsYou
    case .running: Palette.running
    case .inReview: Palette.inReview
    case .done: Palette.done
    case .parked: Palette.parked
    }
  }
}
