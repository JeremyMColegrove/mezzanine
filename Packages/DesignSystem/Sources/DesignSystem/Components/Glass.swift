import SwiftUI

// Liquid Glass (owner, 2026-11-28: the player and round buttons follow Apple, not Netflix).
// The system's glass follows the user's own settings (the Clear / Tinted look, Reduce
// Transparency, Increase Contrast) by itself, so we always use the system APIs and never draw
// our own imitation. Before OS 26 the same places use the system material.

public extension View {
    /// A glass surface behind this view, in `shape` (panels, cards, the player's bars).
    @ViewBuilder
    func glassSurface<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }

    /// The system glass button (capsule by default). Its label keeps the system's adaptive
    /// foreground: glass applies its own vibrancy to it, which a fixed colour (our white or the
    /// app's amber tint) would switch off (Apple: let the material style the content).
    @ViewBuilder
    func glassButton() -> some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            buttonStyle(.glass)
                .tint(nil)
                .foregroundStyle(.primary)
        } else {
            buttonStyle(MaterialButtonStyle())
        }
    }

    /// A round glass button showing only its icon (back, close, settings, player controls). Give
    /// it a `GlassIcon` label so every round button in the app is the same size.
    func glassIconButton() -> some View {
        labelStyle(.iconOnly)
            .buttonBorderShape(.circle)
            .glassButton()
    }
}

/// Groups glass shapes so they blend and morph together, as the system does for related controls.
public struct GlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    public init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 26, macOS 26, tvOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Before OS 26: a material capsule (or circle) that brightens when focused.
private struct MaterialButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MaterialButtonBody(configuration: configuration)
    }

    private struct MaterialButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.metrics) private var metrics
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .font(.system(size: metrics.headlineSize, weight: .semibold))
                .foregroundStyle(isFocused ? Palette.onPrimary : Palette.text)
                .padding(.horizontal, metrics.headlineSize * 0.7)
                .frame(minWidth: metrics.iconButtonSize, minHeight: metrics.iconButtonSize)
                .background {
                    if isFocused {
                        Capsule().fill(Palette.primaryFill)
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.95 : isFocused && metrics.layout == .tv ? 1.08 : 1)
                .animation(Motion.focus, value: isFocused)
                .contentShape(Capsule())
        }
    }
}

/// The label of a round glass button, at the one size every such button uses (medium; owner,
/// 2026-11-28). The glass circle sizes itself around it. `large` is for play/pause.
public struct GlassIcon: View {
    let title: String
    let systemImage: String
    let large: Bool
    @Environment(\.metrics) private var metrics

    public init(_ title: String, systemImage: String, large: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.large = large
    }

    public var body: some View {
        let size: CGFloat = switch metrics.layout {
        case .tv: large ? 34 : 28
        case .regular: large ? 22 : 18
        case .compact: large ? 30 : 22
        }
        Label(title, systemImage: systemImage)
            .font(.system(size: size, weight: .semibold))
            .frame(width: size * 1.5, height: size * 1.5)
    }
}
