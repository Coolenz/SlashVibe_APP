import SwiftUI

struct MainPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                Theme.Colors.mainBackground,
                in: MainPanelShape(radius: Theme.Layout.mainBackgroundRadius)
            )
    }
}
