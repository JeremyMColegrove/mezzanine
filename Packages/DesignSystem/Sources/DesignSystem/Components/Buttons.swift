import SwiftUI

/// The app's buttons. Primary is white at rest and turns amber when focused (TV, keyboard focus);
/// secondary is translucent glass over artwork. Every size comes from `Metrics`.
public struct ActionButtonStyle: ButtonStyle {
    public enum Kind: Sendable {
        /// The main action on a screen: Play, Sign in.
        case primary
        /// Always amber (the welcome screen's single action).
        case accent
        /// Everything else: More info, Trailer, Try again.
        case secondary
    }

    let kind: Kind
    let fillsWidth: Bool

    public init(_ kind: Kind = .primary, fillsWidth: Bool = false) {
        self.kind = kind
        self.fillsWidth = fillsWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        ActionButtonBody(configuration: configuration, kind: kind, fillsWidth: fillsWidth)
    }
}

private struct ActionButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: ActionButtonStyle.Kind
    let fillsWidth: Bool
    @Environment(\.metrics) private var metrics
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .font(.system(size: metrics.headlineSize, weight: kind == .secondary ? .semibold : .bold))
            .labelStyle(ActionLabelStyle())
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, metrics.buttonPadding)
            .frame(minHeight: metrics.buttonHeight)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background(fill, in: RoundedRectangle(cornerRadius: metrics.buttonRadius))
            .overlay {
                if showsRing {
                    RoundedRectangle(cornerRadius: metrics.buttonRadius)
                        .strokeBorder(Palette.focusRing, lineWidth: metrics.focusRingWidth)
                }
            }
            .scaleEffect(scale)
            .opacity(isEnabled ? 1 : 0.45)
            .shadow(color: .black.opacity(isFocused && metrics.layout == .tv ? 0.5 : 0), radius: 20, y: 10)
            .animation(Motion.focus(reduced: reduceMotion), value: isFocused)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: metrics.buttonRadius))
    }

    /// On TV the focused button is the one that's lit; elsewhere it gets a ring for keyboard focus.
    private var highlighted: Bool { isFocused }

    private var showsRing: Bool { isFocused }

    private var fill: Color {
        switch kind {
        case .primary: highlighted ? Palette.accent : Palette.primaryFill
        case .accent: Palette.accent
        case .secondary: highlighted && metrics.layout == .tv ? Palette.text.opacity(0.28) : Palette.glass
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary: highlighted ? Palette.onAccent : Palette.onPrimary
        case .accent: Palette.onAccent
        case .secondary: Palette.text
        }
    }

    private var scale: CGFloat {
        if configuration.isPressed { return 0.97 }
        return isFocused && metrics.layout == .tv && !reduceMotion ? 1.05 : 1
    }
}

private struct ActionLabelStyle: LabelStyle {
    @Environment(\.metrics) private var metrics

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: metrics.headlineSize * 0.45) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

public extension View {
    /// A keyboard shortcut where there is a keyboard (not on tvOS).
    @ViewBuilder
    func shortcut(_ key: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        #if os(tvOS)
        self
        #else
        keyboardShortcut(key, modifiers: modifiers)
        #endif
    }

    /// The default (Return) action where there is a keyboard.
    @ViewBuilder
    func defaultAction() -> some View {
        #if os(tvOS)
        self
        #else
        keyboardShortcut(.defaultAction)
        #endif
    }

    /// A focus section where the platform has them (tvOS, macOS), so moving focus between rows
    /// lands on the nearest item.
    @ViewBuilder
    func focusGroup() -> some View {
        #if os(tvOS) || os(macOS)
        focusSection()
        #else
        self
        #endif
    }
}
