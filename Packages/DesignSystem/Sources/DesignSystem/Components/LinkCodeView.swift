import SwiftUI

/// A sign-in code shown one large character per tile, readable across a room on a TV.
public struct LinkCodeView: View {
    let code: String

    public init(code: String) {
        self.code = code
    }

    public var body: some View {
        HStack(spacing: Theme.Spacing.small * 1.5) {
            ForEach(Array(code.enumerated()), id: \.offset) { _, character in
                Text(String(character))
                    .font(.system(size: 56, weight: .bold, design: .monospaced))
                    .frame(width: 72, height: 88)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sign-in code")
        // Spelled out so VoiceOver reads "V, 8, X, B" rather than a word.
        .accessibilityValue(code.map(String.init).joined(separator: ", "))
    }
}

/// "Code expires in 14:32", updating every second.
public struct CountdownText: View {
    let prefix: LocalizedStringKey
    let deadline: Date

    public init(_ prefix: LocalizedStringKey, until deadline: Date) {
        self.prefix = prefix
        self.deadline = deadline
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, Int(deadline.timeIntervalSince(context.date)))
            Text("\(Text(prefix)) \(remaining / 60):\(String(format: "%02d", remaining % 60))")
                .monospacedDigit()
        }
    }
}

#Preview {
    VStack(spacing: 24) {
        LinkCodeView(code: "V8XB")
        CountdownText("Code expires in", until: .now.addingTimeInterval(900))
    }
    .padding()
}
