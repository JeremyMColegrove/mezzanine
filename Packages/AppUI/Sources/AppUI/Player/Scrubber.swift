import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// The timeline: progress, buffered range, chapter marks, a preview picture while scrubbing.
struct Scrubber: View {
    let model: PlayerModel
    @Binding var scrubTime: TimeInterval?
    let activity: () -> Void
    @State private var hoverTime: TimeInterval?
    @Environment(\.metrics) private var metrics

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let duration = max(model.duration, 1)
            let time = scrubTime ?? model.currentTime
            let fraction = min(1, max(0, time / duration))
            let bar = metrics.layout == .tv ? 10.0 : 5.0
            ZStack(alignment: .leading) {
                // Chapters split the bar into segments with small gaps; hovering or scrubbing names them.
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.text.opacity(0.3)).frame(height: bar)
                    Capsule().fill(Palette.text).frame(width: max(bar, width * fraction), height: bar)
                    ForEach(model.chapters.dropFirst(), id: \.index) { chapter in
                        let gap: CGFloat = metrics.layout == .tv ? 4 : 3
                        Rectangle()
                            .frame(width: gap, height: bar + 2)
                            .offset(x: width * min(1, chapter.start / duration) - gap / 2)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
                Circle()
                    .fill(Palette.text)
                    .frame(width: bar * (scrubTime == nil ? 2.4 : 3), height: bar * (scrubTime == nil ? 2.4 : 3))
                    .offset(x: width * fraction - bar * (scrubTime == nil ? 1.2 : 1.5))
                    .shadow(radius: 3)
                if let shown = scrubTime ?? hoverTime {
                    preview(at: shown, width: width, duration: duration)
                }
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            #if os(macOS)
            .onContinuousHover { phase in
                switch phase {
                case let .active(location): hoverTime = min(1, max(0, location.x / width)) * duration
                case .ended: hoverTime = nil
                }
            }
            #endif
            #if !os(tvOS)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        activity()
                        scrubTime = min(1, max(0, value.location.x / width)) * duration
                    }
                    .onEnded { value in
                        model.seek(to: min(1, max(0, value.location.x / width)) * duration)
                        // After the seek has started (main-actor tasks run in order), which shows its
                        // target at once: dropping the drag position now would flash the old time.
                        Task { scrubTime = nil }
                    }
            )
            #endif
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(ItemText.clock(model.currentTime)) of \(ItemText.clock(model.duration))")
        .accessibilityAdjustableAction { direction in
            model.seek(by: direction == .increment ? 10 : -10)
        }
    }

    @ViewBuilder
    private func preview(at time: TimeInterval, width: CGFloat, duration: TimeInterval) -> some View {
        let x = width * min(1, max(0, time / duration))
        let size = previewSize
        if let image = model.previewImage(at: time) {
            VStack(spacing: 6) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: metrics.cardRadius * 0.8))
                    .overlay(RoundedRectangle(cornerRadius: metrics.cardRadius * 0.8).strokeBorder(Palette.text, lineWidth: metrics.layout == .tv ? 3 : 1.5))
                    .shadow(color: Palette.videoBackground.opacity(0.6), radius: 18, y: 8)
                timeLabel(time)
            }
            .fixedSize()
            .frame(width: size.width)
            .offset(x: min(max(0, x - size.width / 2), max(0, width - size.width)), y: -(size.height + 40) / 2 - 18)
        } else {
            // Centred over the pointer in a fixed slot, since the chapter name makes its width vary.
            timeLabel(time)
                .fixedSize()
                .frame(width: 280)
                .offset(x: min(max(0, x - 140), max(0, width - 280)), y: -30)
        }
    }

    private var previewSize: CGSize {
        let width: CGFloat = metrics.layout == .tv ? 320 : metrics.layout == .regular ? 240 : 180
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }

    /// The time, with the chapter it falls in: its name, or "Chapter 3" when the file has none.
    private func timeLabel(_ time: TimeInterval) -> some View {
        Text(label(at: time))
            .font(.system(size: metrics.captionSize - 1, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Palette.scrim, in: RoundedRectangle(cornerRadius: 6))
    }

    private func label(at time: TimeInterval) -> String {
        guard model.chapters.count > 1, let chapter = model.chapters.last(where: { $0.start <= time }) else {
            return ItemText.clock(time)
        }
        let name = chapter.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(chapter.index)"
        return "\(name) · \(ItemText.clock(time))"
    }
}
