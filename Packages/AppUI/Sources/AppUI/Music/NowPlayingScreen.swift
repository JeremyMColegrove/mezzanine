import AppCore
import DesignSystem
import MediaCore
import PlaybackKit
import SwiftUI

/// The song playing, full screen: its cover over a blur of itself, the song, the time, the
/// controls, and up next beside it (under it on iPhone). Back (Menu on the remote, Esc on the
/// Mac) closes it; the music plays on.
struct NowPlayingScreen: View {
    let music: MusicPlayer
    @Environment(\.metrics) private var metrics
    @State private var showsQueue = false

    var body: some View {
        ZStack {
            background
            if metrics.layout == .compact {
                compact
            } else {
                wide
            }
        }
        .overlay(alignment: .topLeading) {
            Button { close() } label: { GlassIcon("Close", systemImage: "chevron.down") }
                .glassIconButton()
                .shortcut(.escape, modifiers: [])
                .padding(metrics.layout == .tv ? 0 : metrics.screenMargin * 0.5)
                .padding(.top, metrics.layout == .regular ? 28 : 0)
                #if os(tvOS)
                .hidden()
                #endif
        }
        #if os(tvOS)
        .onExitCommand { close() }
        #endif
        .onChange(of: music.isActive) { _, active in if !active { close() } }
    }

    private func close() { music.showsNowPlaying = false }

    @ViewBuilder
    private var background: some View {
        ZStack {
            Palette.background
            if let song = music.current {
                RemoteImage(url: music.artworkURL(for: song, size: 600), maxPixelSize: 600) { Color.clear }
                    .blur(radius: 80)
                    .opacity(0.55)
                    .scaleEffect(1.3)
            }
            Palette.scrim
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: Layouts

    private var wide: some View {
        HStack(alignment: .center, spacing: metrics.screenMargin) {
            VStack(alignment: .leading, spacing: metrics.bodySize * 1.2) {
                cover
                    .frame(maxWidth: metrics.layout == .tv ? 620 : 420)
                details
                NowPlayingControls(music: music)
            }
            .frame(maxWidth: metrics.layout == .tv ? 620 : 420)
            UpNextList(music: music)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, metrics.screenMargin)
        .padding(.vertical, metrics.screenMarginVertical)
        .focusGroup()
    }

    private var compact: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 44)
            if showsQueue {
                UpNextList(music: music)
                    .transition(.opacity)
            } else {
                cover
                    .padding(.horizontal, 12)
                    .transition(.opacity)
                Spacer(minLength: 0)
            }
            details.frame(maxWidth: .infinity, alignment: .leading)
            NowPlayingControls(music: music)
            Button { withAnimation(.easeInOut(duration: 0.25)) { showsQueue.toggle() } } label: {
                Label(showsQueue ? "Hide Up Next" : "Up Next", systemImage: "list.bullet")
            }
            .buttonStyle(ActionButtonStyle(.secondary))
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
    }

    @ViewBuilder
    private var cover: some View {
        if let song = music.current {
            RemoteImage(url: music.artworkURL(for: song, size: 1200), maxPixelSize: 1200, systemImage: "music.note")
                .aspectRatio(1, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: metrics.cardRadius * 1.5))
                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                .scaleEffect(music.isPlaying ? 1 : 0.92)
                .animation(.spring(duration: 0.4), value: music.isPlaying)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var details: some View {
        if let song = music.current {
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).textRole(.title).foregroundStyle(Palette.text).lineLimit(2)
                if let artist = MusicPlayer.artist(of: song) {
                    Text(artist).textRole(.headline).foregroundStyle(Palette.textBody).lineLimit(1)
                }
                let album = [song.parentTitle, music.format.map(Self.formatText)].compactMap(\.self).joined(separator: " · ")
                if !album.isEmpty {
                    Text(album).textRole(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// "FLAC · 24-bit · 96 kHz", "AAC · 44.1 kHz".
    static func formatText(_ format: MusicFormat) -> String {
        let rate = Double(format.sampleRate) / 1000
        let kHz = rate == rate.rounded() ? String(Int(rate)) : String(format: "%.1f", rate)
        return ([format.codec.uppercased()] + (format.isLossless ? format.bitDepth.map { ["\($0)-bit"] } ?? [] : []) + ["\(kHz) kHz"])
            .joined(separator: " · ")
    }
}

// MARK: Controls

private struct NowPlayingControls: View {
    let music: MusicPlayer
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(spacing: metrics.bodySize) {
            NowPlayingTimeline(music: music)
            HStack(spacing: metrics.layout == .tv ? 36 : 24) {
                toggle(music.queue.isShuffled ? "Shuffle On" : "Shuffle Off", systemImage: "shuffle", on: music.queue.isShuffled) {
                    music.setShuffled(!music.queue.isShuffled)
                }
                Spacer(minLength: 0)
                Button { music.previous() } label: { GlassIcon("Previous", systemImage: "backward.fill") }
                    .glassIconButton()
                Button { music.togglePlayPause() } label: {
                    GlassIcon(music.isPlaying ? "Pause" : "Play", systemImage: music.isPlaying ? "pause.fill" : "play.fill", large: true)
                }
                .glassIconButton()
                Button { music.next() } label: { GlassIcon("Next", systemImage: "forward.fill") }
                    .glassIconButton()
                    .disabled(!music.canSkipForward)
                Spacer(minLength: 0)
                toggle(repeatTitle, systemImage: music.queue.repeatMode == .one ? "repeat.1" : "repeat",
                       on: music.queue.repeatMode != .off) { music.cycleRepeat() }
            }
            .focusGroup()
        }
    }

    private var repeatTitle: String {
        switch music.queue.repeatMode {
        case .off: "Repeat Off"
        case .all: "Repeat All"
        case .one: "Repeat One"
        }
    }

    private func toggle(_ title: String, systemImage: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            GlassIcon(title, systemImage: systemImage)
                .foregroundStyle(on ? Palette.accent : Palette.textSecondary)
        }
        .buttonStyle(.plain)
        .labelStyle(.iconOnly)
        .help(title)
    }
}

/// The song's time. A slider where there's a pointer or touch; a bar on Apple TV.
private struct NowPlayingTimeline: View {
    let music: MusicPlayer
    @State private var dragging: Double?
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(spacing: 4) {
            let duration = max(music.duration, 0.1)
            #if os(tvOS)
            WatchProgressBar(min(1, music.currentTime / duration))
            #else
            Slider(value: Binding(get: { dragging ?? music.currentTime }, set: { dragging = $0 }), in: 0...duration) { editing in
                if !editing, let target = dragging {
                    music.seek(to: target)
                    dragging = nil
                }
            }
            .tint(Palette.text)
            .accessibilityLabel("Position")
            .accessibilityValue(ItemText.spokenDuration(dragging ?? music.currentTime))
            #endif
            HStack {
                Text(ItemText.clock(dragging ?? music.currentTime))
                Spacer()
                Text("-" + ItemText.clock(max(0, music.duration - (dragging ?? music.currentTime))))
            }
            .textRole(.caption)
            .monospacedDigit()
            .foregroundStyle(Palette.textSecondary)
            .accessibilityHidden(true)
        }
    }
}

// MARK: Up next

private struct UpNextList: View {
    let music: MusicPlayer
    @Environment(\.metrics) private var metrics

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.bodySize * 0.6) {
            HStack {
                Text("Up Next").textRole(.rowTitle).foregroundStyle(Palette.text)
                Spacer()
                if !music.queue.upNext.isEmpty {
                    Button("Clear") { music.clearUpNext() }
                        .buttonStyle(ActionButtonStyle(.secondary))
                }
            }
            if music.queue.upNext.isEmpty {
                Text(music.queue.repeatMode == .all ? "The queue starts over after this song." : "Nothing after this song.")
                    .textRole(.body)
                    .foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(music.queue.upNext) { entry in
                            QueueRow(music: music, entry: entry)
                        }
                    }
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .focusGroup()
    }
}

private struct QueueRow: View {
    let music: MusicPlayer
    let entry: MusicQueue.Entry
    @Environment(\.metrics) private var metrics

    var body: some View {
        let size: CGFloat = metrics.layout == .tv ? 64 : 44
        Button { music.jump(to: entry.id) } label: {
            HStack(spacing: metrics.bodySize * 0.8) {
                RemoteImage(url: music.artworkURL(for: entry.item, size: 120), maxPixelSize: 120, systemImage: "music.note")
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.item.title).textRole(.body).foregroundStyle(Palette.text).lineLimit(1)
                    if let artist = MusicPlayer.artist(of: entry.item) {
                        Text(artist).textRole(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(ItemText.clock(entry.item.duration ?? 0)).textRole(.caption).monospacedDigit().foregroundStyle(Palette.textTertiary)
            }
        }
        .buttonStyle(ListRowButtonStyle())
        .contextMenu {
            Button(role: .destructive) { music.remove(entry.id) } label: { Label("Remove from Queue", systemImage: "minus.circle") }
        }
        .accessibilityHint("Plays this song now")
    }
}
