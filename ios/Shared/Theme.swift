import SwiftUI

// Everything here is Apple's own, so the app looks and behaves like the rest of the iPhone.
// iOS 26 and later draw the glass; older versions get their usual buttons.
extension View {
    /// The one main action on a screen.
    @ViewBuilder func mainAction() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).controlSize(.large)
        } else {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    @ViewBuilder func quietAction() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass).controlSize(.large)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    /// The small line under a title in the top bar.
    @ViewBuilder func barSubtitle(_ text: String) -> some View {
        if #available(iOS 26, *) { navigationSubtitle(text) } else { self }
    }

    @ViewBuilder func barTitleHidden(_ hidden: Bool) -> some View {
        if #available(iOS 18, *) { toolbar(removing: hidden ? .title : nil) } else { self }
    }

    /// Before the glass, photos under the top bar need its usual background.
    @ViewBuilder func solidBarBeforeGlass() -> some View {
        if #available(iOS 26, *) { self } else { toolbarBackground(.visible, for: .navigationBar) }
    }

    /// A list row without the grey card behind it.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

/// A symbol the size of a photo in a list, so names line up.
struct SymbolTile: View {
    let symbol: String
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55))
            .foregroundStyle(.tint)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
