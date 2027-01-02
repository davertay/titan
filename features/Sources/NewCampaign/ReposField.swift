import Design
import DraftForm
import SwiftUI

struct ReposField: View {
  @Bindable
  var model: NewCampaignModel

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        model.reposButtonTapped()
      } label: {
        HStack {
          Text(model.reposTitle)
            .lineLimit(1)
            .foregroundStyle(model.draft.repoNames.isEmpty ? Palette.mute : Palette.ink)
          Spacer()
          Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
        }
      }
      .accessibilityLabel("Repos it might touch")
      .accessibilityValue(model.reposTitle)
      .popover(isPresented: $model.isShowingRepos, arrowEdge: .bottom) { repos }
      Text(model.reposHint)
        .font(.system(size: 13))
        .foregroundStyle(Palette.mute)
        // A change in height would move the popover while the user is clicking in it.
        .lineLimit(2, reservesSpace: true)
    }
  }

  private var repos: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach(model.options.repoNames, id: \.self) { name in
          let isChosen = model.draft.repoNames.contains(name)
          PickerRowView(title: name, systemImage: isChosen ? "checkmark" : nil) {
            model.repoTapped(name)
          }
          .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
      }
      .padding(12)
    }
    .frame(width: 260)
    .frame(maxHeight: 240)
    .foregroundStyle(Palette.ink)
    .focusable()
    .focusEffectDisabled()
    .onExitCommand { model.isShowingRepos = false }
  }
}
