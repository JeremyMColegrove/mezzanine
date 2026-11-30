import AppCore
import DesignSystem
import SwiftUI

// Audio, subtitles and quality are native menus on glass buttons (the system draws them in
// Liquid Glass and follows the user's settings), as in Apple's own player. Mac and iPhone: one
// tracks button and an options button. Apple TV: separate Subtitles, Audio and Quality buttons above the
// timeline (swipe up to reach them), sync adjusted in place in the same row.

/// Audio and subtitle tracks, with a checkmark on the current ones.
struct TracksMenu: View {
    let model: PlayerModel

    var body: some View {
        Menu {
            Section("Audio") { AudioPicker(model: model) }
            Section("Subtitles") { SubtitlePicker(model: model) }
        } label: {
            GlassIcon("Audio and subtitles", systemImage: "captions.bubble")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
        .help("Audio and Subtitles (A, S)")
    }
}

/// Apple TV: subtitles on their own round glass button, opening the system's compact glass menu
/// beside it (as in the TV app), so the picture stays in view while choosing. "Subtitle Timing…"
/// hands over to the timing control in the same row.
struct SubtitlesMenu: View {
    let model: PlayerModel
    let adjustTiming: () -> Void

    var body: some View {
        Menu {
            Section("Subtitles") { SubtitlePicker(model: model) }
            if !model.subtitlesOff {
                Section {
                    Button(action: adjustTiming) {
                        Label("Subtitle Timing…  \(SyncValue.text(model.subtitleOffset))", systemImage: "timer")
                    }
                }
            }
        } label: {
            GlassIcon("Subtitles", systemImage: model.subtitlesOff ? "captions.bubble" : "captions.bubble.fill")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
    }
}

/// Apple TV: the audio tracks, the same way, and "Audio Delay…" where the engine supports it.
struct AudioMenu: View {
    let model: PlayerModel
    let adjustDelay: () -> Void

    var body: some View {
        Menu {
            Section("Audio") { AudioPicker(model: model) }
            if model.supportsAudioDelay {
                Section {
                    Button(action: adjustDelay) {
                        Label("Audio Delay…  \(SyncValue.text(model.audioDelay))", systemImage: "timer")
                    }
                }
            }
        } label: {
            GlassIcon("Audio", systemImage: "speaker.wave.2")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
    }
}

/// Apple TV: quality (Auto, Original, the server's conversions), the same way.
struct QualityMenu: View {
    let model: PlayerModel

    var body: some View {
        Menu {
            Section("Quality") {
                Picker("Quality", selection: Binding(get: { model.selectedQualityOption }, set: { model.selectQualityOption($0) })) {
                    ForEach(model.qualityOptions) { Text(model.title(for: $0)).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            GlassIcon("Quality", systemImage: "gauge.with.dots.needle.67percent")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
    }
}

/// A sync offset as the player shows it: "+0.20 s".
enum SyncValue {
    static func text(_ value: Double) -> String { String(format: "%+.2f s", value) }

    /// One step earlier or later, kept to hundredths so repeated steps don't drift.
    static func step(_ value: Double, by step: Double) -> Double { ((value + step) * 100).rounded() / 100 }
}

/// The subtitle choices as an inline picker (a checkmark on the current one), for a menu.
private struct SubtitlePicker: View {
    let model: PlayerModel

    var body: some View {
        Picker("Subtitles", selection: Binding(
            get: { model.subtitlesOff ? nil : model.subtitleOptions.first(where: \.isSelected)?.id },
            set: { model.selectSubtitle($0) }
        )) {
            Text("Off").tag(String?.none)
            ForEach(model.subtitleOptions) { Text($0.title).tag(Optional($0.id)) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

private struct AudioPicker: View {
    let model: PlayerModel

    var body: some View {
        Picker("Audio", selection: Binding(
            get: { model.audioOptions.first(where: \.isSelected)?.id ?? "" },
            set: { model.selectAudio($0) }
        )) {
            ForEach(model.audioOptions) { Text($0.title).tag($0.id) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

/// Quality, and the sync adjustments (a small popover, since they need − and +).
struct PlaybackOptionsMenu: View {
    let model: PlayerModel
    @Binding var showsSync: Bool

    var body: some View {
        Menu {
            if !model.qualityOptions.isEmpty {
                Section("Quality") {
                    Picker("Quality", selection: Binding(get: { model.selectedQualityOption }, set: { model.selectQualityOption($0) })) {
                        ForEach(model.qualityOptions) { Text(model.title(for: $0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            Section {
                Button { showsSync = true } label: { Label("Subtitle and Audio Sync…", systemImage: "slider.horizontal.3") }
            }
        } label: {
            GlassIcon("Playback options", systemImage: "gearshape")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
        .help("Quality and Sync")
    }
}

/// Subtitle timing and audio delay: − / value / +.
struct SyncAdjustView: View {
    let model: PlayerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SyncRow(label: "Subtitle timing", value: model.subtitleOffset, step: 0.1,
                    note: "Remembered for this title", set: model.setSubtitleOffset)
            if model.supportsAudioDelay {
                SyncRow(label: "Audio delay", value: model.audioDelay, step: 0.05, note: nil, set: model.setAudioDelay)
            }
        }
        .padding(20)
        .frame(minWidth: 280)
    }
}

struct SyncRow: View {
    let label: String
    let value: Double
    let step: Double
    let note: String?
    let set: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label).font(.headline)
                Spacer()
                if value != 0 {
                    Button("Reset") { set(0) }.glassButton().controlSize(.small)
                }
            }
            HStack(spacing: 14) {
                Button { set(SyncValue.step(value, by: -step)) } label: { GlassIcon("Earlier", systemImage: "minus") }
                    .glassIconButton()
                Text(SyncValue.text(value))
                    .font(.title3.monospacedDigit())
                    .frame(minWidth: 90)
                Button { set(SyncValue.step(value, by: step)) } label: { GlassIcon("Later", systemImage: "plus") }
                    .glassIconButton()
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// The sleep timer: Off, a length, or the end of this episode or film. The moon fills while one is
/// set, and the menu says when it ends.
struct SleepTimerMenu: View {
    let model: PlayerModel

    var body: some View {
        Menu {
            Section {
                Picker("Sleep Timer", selection: Binding(get: { model.sleepTimer }, set: { model.setSleepTimer($0) })) {
                    Text("Off").tag(PlayerModel.SleepTimer?.none)
                    ForEach(PlayerModel.SleepTimer.choices) { Text(title(for: $0)).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text(header)
            }
        } label: {
            GlassIcon("Sleep timer", systemImage: model.sleepTimer == nil ? "moon.zzz" : "moon.zzz.fill")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .glassIconButton()
        .help("Sleep Timer")
    }

    private var header: String {
        if let deadline = model.sleepDeadline {
            return "Sleep Timer · Stops at \(deadline.formatted(date: .omitted, time: .shortened))"
        }
        return "Sleep Timer"
    }

    private func title(for timer: PlayerModel.SleepTimer) -> String {
        switch timer {
        case let .minutes(minutes) where minutes >= 60 && minutes % 60 == 0: minutes == 60 ? "1 Hour" : "\(minutes / 60) Hours"
        case let .minutes(minutes) where minutes > 60: "\(minutes / 60) h \(minutes % 60) min"
        case let .minutes(minutes): "\(minutes) Minutes"
        case .endOfItem: model.endOfItemTitle
        }
    }
}
