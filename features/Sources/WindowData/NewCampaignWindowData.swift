import Foundation

/// Identifies one draft. Use a new `id` to open another New Campaign window.
public struct NewCampaignWindowData: Codable, Hashable, Sendable {
  public let id: UUID

  public init(id: UUID) {
    self.id = id
  }
}
