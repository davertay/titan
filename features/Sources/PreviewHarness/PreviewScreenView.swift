#if DEBUG
  import SwiftUI

  public struct PreviewScreenView: View {
    // Held in state so that models created by the screen survive re-renders.
    @State
    private var content: AnyView

    public init(screen: PreviewScreen) {
      _content = State(wrappedValue: screen.content())
    }

    public var body: some View {
      content
    }
  }
#endif
