import SwiftUI
import WorkflowDatabase

extension Workflow.Kind {
  public var title: String {
    switch self {
    case .bug: "bug"
    case .feature: "feature"
    case .prototype: "prototype"
    case .investigation: "investigation"
    }
  }

  public var color: Color {
    switch self {
    case .bug: Palette.bug
    case .feature: Palette.feature
    case .prototype: Palette.prototype
    case .investigation: Palette.investigation
    }
  }

  public var chipColor: Color {
    switch self {
    case .bug: Palette.bugChip
    case .feature: Palette.featureChip
    case .prototype: Palette.prototypeChip
    case .investigation: Palette.investigationChip
    }
  }
}
