import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// Apple TV: current time, chapter, "Ends at", time left. Its own view, so the chrome around it
/// (and the menus in it) isn't rebuilt on every clock tick.
struct TVTimesRow: View {
    let model: PlayerModel
    let scrub: ScrubPosition
    @Environment(\.metrics) private var metrics

    var body: some View {
        let position = scrub.time ?? model.currentTime
        HStack(spacing: metrics.cardSpacing) {
            Text(ItemText.clock(position)).fontWeight(.semibold)
            if let chapter = model.chapters.last(where: { $0.start <= position })?.title, !chapter.isEmpty {
                Text(chapter).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let endsAt = ItemText.endsAt(position: position, duration: model.duration) {
                Text(endsAt)
            }
            Text("−" + ItemText.clock(max(0, model.duration - position))).fontWeight(.semibold)
        }
        .font(.system(size: metrics.captionSize).monospacedDigit())
    }
}

/// Mac and iPhone: one piece of the position as text (elapsed, time left, or chapter and "Ends
/// at"), each its own view for the same reason as `TVTimesRow`.
struct PositionText: View {
    enum Kind { case elapsed, remaining, details }

    let model: PlayerModel
    let scrub: ScrubPosition
    let kind: Kind

    var body: some View {
        let position = scrub.time ?? model.currentTime
        switch kind {
        case .elapsed:
            Text(ItemText.clock(position))
        case .remaining:
            Text("−" + ItemText.clock(max(0, model.duration - position)))
        case .details:
            let chapter = model.chapters.last { $0.start <= position }?.title
            Text([chapter?.isEmpty == false ? chapter : nil, ItemText.endsAt(position: position, duration: model.duration)]
                .compactMap(\.self).joined(separator: "  ·  "))
        }
    }
}

#if os(tvOS)
/// Apple TV: Subtitles, Audio and Quality, round glass buttons above the timeline at the right (as
/// in the TV app). Each opens the system's compact glass menu beside it, over the picture rather
/// than covering it. Subtitle timing and audio delay adjust here too, in a small − value + control
/// to the left of the buttons, so the subtitles can be watched moving while it's adjusted. Down or
/// Back leaves the control, then returns to the video; play/pause still works here.
struct TVTrackButtons: View {
    enum Adjusting { case subtitleTiming, audioDelay }

    let model: PlayerModel
    var focus: FocusState<PlayerScreen.PlayerFocus?>.Binding
    let leave: () -> Void
    @State private var adjusting: Adjusting?
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: 20) {
            if let adjusting {
                syncControl(adjusting)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            GlassGroup(spacing: 20) {
                HStack(spacing: 20) {
                    SubtitlesMenu(model: model) { adjust(.subtitleTiming) }
                        .focused(focus, equals: .subtitles)
                    if !model.audioOptions.isEmpty {
                        AudioMenu(model: model) { adjust(.audioDelay) }
                            .focused(focus, equals: .audio)
                    }
                    if !model.qualityOptions.isEmpty {
                        QualityMenu(model: model)
                            .focused(focus, equals: .quality)
                    }
                    SleepTimerMenu(model: model)
                        .focused(focus, equals: .sleep)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: adjusting)
        .focusSection()
        .onMoveCommand { if $0 == .down { back() } }
        .onExitCommand(perform: back)
        .onPlayPauseCommand { model.togglePlayPause() }
    }

    private func syncControl(_ kind: Adjusting) -> some View {
        let value = kind == .subtitleTiming ? model.subtitleOffset : model.audioDelay
        let step = kind == .subtitleTiming ? 0.1 : 0.05
        let set: (Double) -> Void = kind == .subtitleTiming ? model.setSubtitleOffset : model.setAudioDelay
        return HStack(spacing: 16) {
            Text(kind == .subtitleTiming ? "Subtitle timing" : "Audio delay")
                .font(.system(size: metrics.captionSize, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
                .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
            GlassGroup(spacing: 16) {
                HStack(spacing: 16) {
                    Button { set(SyncValue.step(value, by: -step)) } label: { GlassIcon("Earlier", systemImage: "minus") }
                        .glassIconButton()
                        .focused(focus, equals: .earlier)
                    Text(SyncValue.text(value))
                        .font(.system(size: metrics.headlineSize, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.default, value: value)
                        .frame(minWidth: metrics.headlineSize * 4.4)
                        .shadow(color: Palette.videoBackground.opacity(0.5), radius: 8)
                    Button { set(SyncValue.step(value, by: step)) } label: { GlassIcon("Later", systemImage: "plus") }
                        .glassIconButton()
                        .focused(focus, equals: .later)
                    if value != 0 {
                        Button { set(0) } label: { GlassIcon("Reset", systemImage: "arrow.counterclockwise") }
                            .glassIconButton()
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(kind == .subtitleTiming ? "Subtitle timing" : "Audio delay")
    }

    private func adjust(_ kind: Adjusting) {
        adjusting = kind
        // After the menu has closed and handed focus back to its button.
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            focus.wrappedValue = .later
        }
    }

    /// Out of the sync control back to its menu's button; from the buttons, back to the video.
    private func back() {
        guard let kind = adjusting else { return leave() }
        adjusting = nil
        focus.wrappedValue = kind == .subtitleTiming ? .subtitles : .audio
    }
}
#endif
