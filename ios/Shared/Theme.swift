import SwiftUI

enum Theme {
    private static let folderColors: [Color] = [
        Color(red: 0.93, green: 0.49, blue: 0.24), Color(red: 0.13, green: 0.55, blue: 0.73),
        Color(red: 0.80, green: 0.32, blue: 0.42), Color(red: 0.24, green: 0.60, blue: 0.40),
        Color(red: 0.80, green: 0.60, blue: 0.10), Color(red: 0.40, green: 0.45, blue: 0.78)
    ]

    /// The same folder always gets the same color, so you learn to spot it.
    static func color(for folder: String) -> Color {
        let sum = folder.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFFFF }
        return folderColors[sum % folderColors.count]
    }
}

extension View {
    /// The one main action on a screen.
    @ViewBuilder func mainAction() -> some View {
        if #available(iOS 26.0, *) {
            buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.capsule)
        } else {
            buttonStyle(.borderedProminent).controlSize(.large).buttonBorderShape(.capsule)
        }
    }

    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
    }
}

struct FolderBadge: View {
    let path: String
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: size * 0.45))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.color(for: path).gradient, in: .rect(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}
