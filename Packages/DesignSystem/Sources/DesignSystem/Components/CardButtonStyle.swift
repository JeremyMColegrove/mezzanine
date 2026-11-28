import SwiftUI

/// For posters and episode rows: no button chrome, a lift and an accent outline when focused
/// (keyboard, arrow keys, the Siri Remote), a slight press. Works without hover (rule 5).
public struct CardButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration)
    }

    private struct CardBody: View {
        let configuration: Configuration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.97 : isFocused ? 1.04 : 1)
                .overlay {
                    if isFocused {
                        RoundedRectangle(cornerRadius: Theme.cornerRadius + 3)
                            .strokeBorder(Theme.accent, lineWidth: 3)
                            .padding(-5)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: isFocused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                .contentShape(Rectangle())
        }
    }
}
