import SwiftUI

/// Black, silver, and no colour of its own: the only colour comes from your photos.
enum Theme {
    static let surface = Color(red: 0.106, green: 0.110, blue: 0.125)
    static let quiet = Color(red: 0.63, green: 0.64, blue: 0.67)
    static let silver = LinearGradient(
        stops: [.init(color: .white, location: 0), .init(color: Color(red: 0.945, green: 0.953, blue: 0.969), location: 0.55),
                .init(color: Color(red: 0.725, green: 0.745, blue: 0.784), location: 1)],
        startPoint: .top, endPoint: .bottom)
}

private struct SilverButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isEnabled ? Color.black : Theme.quiet)
            .tint(.black)
            .padding(.horizontal, 26)
            .frame(minHeight: 58)
            .background(isEnabled ? AnyShapeStyle(Theme.silver) : AnyShapeStyle(Theme.surface), in: .capsule)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

private struct DarkButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 26)
            .frame(minHeight: 54)
            .background(Theme.surface, in: .capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension View {
    /// The one main action on a screen.
    func mainAction() -> some View { buttonStyle(SilverButton()) }

    func quietAction() -> some View { buttonStyle(DarkButton()) }

    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: .rect(cornerRadius: 24, style: .continuous))
    }

    /// Dark, wide lettering and white controls, for the app and the share sheet alike.
    func appStyle() -> some View {
        fontWidth(.expanded).tint(.white).preferredColorScheme(.dark)
    }
}

/// The dark square that stands in for a photo.
struct SymbolTile: View {
    let symbol: String
    var size: CGFloat = 52

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.38, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.surface, in: .rect(cornerRadius: size * 0.29, style: .continuous))
            .accessibilityHidden(true)
    }
}
