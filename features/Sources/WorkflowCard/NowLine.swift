import WorkflowDatabase

struct NowLine: Equatable {
  enum Icon: CaseIterable {
    case question
    case flaggedReview
    case parkedDiscovery
    case fault
    case readyToTry
    case activity
    case pullRequest
    case checkmark
    case pause
  }

  let icon: Icon
  /// The text up to and including the first colon, or empty if there is none.
  let emphasis: String
  let remainder: String

  init(text: String, status: Workflow.Status) {
    icon = Icon(status: status)
    if let colon = text.firstIndex(of: ":"), colon != text.startIndex {
      emphasis = String(text[...colon])
      remainder = String(text[text.index(after: colon)...])
    } else {
      emphasis = ""
      remainder = text
    }
  }
}

extension NowLine.Icon {
  fileprivate init(status: Workflow.Status) {
    switch status {
    case .needsYou(.question): self = .question
    case .needsYou(.flaggedReview): self = .flaggedReview
    case .needsYou(.parkedDiscovery): self = .parkedDiscovery
    case .needsYou(.fault): self = .fault
    case .needsYou(.readyToTry): self = .readyToTry
    case .running: self = .activity
    case .inReview: self = .pullRequest
    case .done: self = .checkmark
    case .parked: self = .pause
    }
  }

  var systemName: String {
    switch self {
    case .question: "questionmark.circle"
    case .flaggedReview: "flag"
    case .parkedDiscovery: "exclamationmark.magnifyingglass"
    case .fault: "exclamationmark.triangle"
    case .readyToTry: "play"
    case .activity: "clock"
    case .pullRequest: "arrow.triangle.pull"
    case .checkmark: "checkmark"
    case .pause: "pause"
    }
  }
}
