import SwiftUI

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

