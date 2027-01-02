struct CampaignSection: Identifiable {
  enum Name: CaseIterable {
    case designing
    case building
    case parked
    case done

    var title: String {
      switch self {
      case .designing: "Designing"
      case .building: "Building"
      case .parked: "Parked"
      case .done: "Done"
      }
    }
  }

  let name: Name
  let cards: [CampaignCardModel]

  var id: Name { name }
}

extension Campaign.Stage {
  var sectionName: CampaignSection.Name {
    switch self {
    case .designing: .designing
    case .building: .building
    case .parked: .parked
    case .done: .done
    }
  }
}
