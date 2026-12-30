enum WorkflowGrouping: CaseIterable {
  case flat
  case byRepo

  var title: String {
    switch self {
    case .flat: "Flat"
    case .byRepo: "By repo"
    }
  }
}
