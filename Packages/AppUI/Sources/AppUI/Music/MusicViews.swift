import AppCore
import DesignSystem
import MediaCore
import PlaybackKit
import SwiftUI

// M9: music on title pages, the mini player, and the Apple TV top bar's Now Playing button.

// MARK: Album and artist pages

/// Play and Shuffle for an album or artist, with Play Next and Add to Queue in a menu.
struct MusicActions: View {
    let item: MediaItem
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics

    var body: some View {
        let compact = metrics.layout == .compact
        HStack(spacing: metrics.cardSpacing * 0.5) {
            Button { Task { await library.music.play(item) } } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(ActionButtonStyle(.primary, fillsWidth: compact))
                .defaultAction()
            Button { Task { await library.music.play(item, shuffled: true) } } label: { Label("Shuffle", systemImage: "shuffle") }
                .buttonStyle(ActionButtonStyle(.secondary, fillsWidth: compact))
            Menu {
                QueueMenuItems(item: item)
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .menuStyle(.button)
            .buttonStyle(ActionButtonStyle(.secondary))
            .labelStyle(.iconOnly)
            .fixedSize()
            .help("Play Next or Add to Queue")
        }
        .focusGroup()
    }
}

/// Play Next / Add to Queue, for menus and context menus.
struct QueueMenuItems: View {
    let item: MediaItem
    @Environment(LibraryModel.self) private var library

    var body: some View {
        Button { Task { await library.music.playNext(item) } } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { Task { await library.music.addToQueue(item) } } label: { Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }
    }
}

/// An album's songs, disc by disc; choosing one plays the album from there.
struct TrackList: View {
    let items: [MediaItem]
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics

    var body: some View {
        let songs = MusicPlayer.inAlbumOrder(items)
        let discs = Set(songs.map { $0.parentIndex ?? 1 })
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                if discs.count > 1, index == 0 || songs[index - 1].parentIndex != song.parentIndex {
                    Text("Disc \(song.parentIndex ?? 1)")
                        .textRole(.headline)
                        .foregroundStyle(Palette.textSecondary)
                        .padding(.top, index == 0 ? 0 : metrics.bodySize)
                        .padding(.bottom, 4)
                }
                TrackRow(song: song, isCurrent: library.music.current?.id == song.id,
                         isPlaying: library.music.isPlaying) {
                    library.music.play(songs, startingAt: index)
                }
            }
        }
        .frame(maxWidth: metrics.layout == .tv ? 1200 : 820)
        .padding(.horizontal, metrics.screenMargin)
    }
}

private struct TrackRow: View {
    let song: MediaItem
    let isCurrent: Bool
    let isPlaying: Bool
    let play: () -> Void
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: play) {
            HStack(spacing: metrics.bodySize) {
                Group {
                    if isCurrent {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                            .foregroundStyle(Palette.accent)
                            .accessibilityLabel(isPlaying ? "Playing" : "Paused")
                    } else {
                        Text(song.index.map(String.init) ?? "").monospacedDigit().foregroundStyle(Palette.textTertiary)
                    }
                }
                .frame(width: metrics.bodySize * 2, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).foregroundStyle(isCurrent ? Palette.accent : Palette.text).lineLimit(1)
                    // A compilation's songs name their own artist.
                    if let artist = song.originalTitle, !artist.isEmpty {
                        Text(artist).textRole(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: metrics.bodySize)
                Text(ItemText.clock(song.duration ?? 0)).monospacedDigit().foregroundStyle(Palette.textTertiary)
            }
            .textRole(.body)
        }
        .buttonStyle(ListRowButtonStyle())
        .contextMenu { QueueMenuItems(item: song) }
        .accessibilityHint("Plays the album from this song")
    }
}

/// A full-width row: a soft highlight when focused (TV, keyboard) or pressed.
struct ListRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ListRowBody(configuration: configuration)
    }

    private struct ListRowBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused
        @Environment(\.metrics) private var metrics
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .padding(.vertical, metrics.layout == .tv ? 14 : 8)
                .padding(.horizontal, metrics.layout == .tv ? 20 : 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(fill, in: RoundedRectangle(cornerRadius: metrics.buttonRadius))
                .scaleEffect(isFocused && metrics.layout == .tv && !reduceMotion ? 1.02 : 1)
                .animation(Motion.focus(reduced: reduceMotion), value: isFocused)
                .contentShape(Rectangle())
        }

        private var fill: Color {
            if isFocused { return metrics.layout == .tv ? Palette.raised : Palette.surface }
            return configuration.isPressed ? Palette.surface : .clear
        }
    }
}

// MARK: Mini player

/// What's playing, at the bottom of the screen (iPhone above the tab bar, the Mac's window):
/// the cover, the song, play/pause and next. Choosing it opens Now Playing.
struct MusicMiniBar: View {
    let music: MusicPlayer
    @Environment(\.metrics) private var metrics

    var body: some View {
        if let song = music.current {
            HStack(spacing: 12) {
                Button { music.showsNowPlaying = true } label: {
                    HStack(spacing: 12) {
                        RemoteImage(url: music.artworkURL(for: song, size: 120), maxPixelSize: 120, systemImage: "music.note")
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(song.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Palette.text).lineLimit(1)
                            if let artist = MusicPlayer.artist(of: song) {
                                Text(artist).font(.system(size: 13)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Now Playing: \(song.title)")
                .accessibilityHint("Opens Now Playing")
                Button { music.togglePlayPause() } label: {
                    GlassIcon(music.isPlaying ? "Pause" : "Play", systemImage: music.isPlaying ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.plain)
                .labelStyle(.iconOnly)
                Button { music.next() } label: { GlassIcon("Next", systemImage: "forward.fill") }
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
                    .disabled(!music.canSkipForward)
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) {
                MusicProgressLine(music: music).padding(.horizontal, 14)
            }
            .glassSurface(in: Capsule())
            .frame(maxWidth: 560)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

/// A hairline of how far through the song it is.
private struct MusicProgressLine: View {
    let music: MusicPlayer

    var body: some View {
        GeometryReader { proxy in
            let fraction = music.duration > 0 ? min(1, music.currentTime / music.duration) : 0
            Capsule().fill(Palette.text.opacity(0.7))
                .frame(width: proxy.size.width * fraction, height: 2)
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

/// Apple TV's top bar: opens Now Playing while music is loaded.
struct NowPlayingButton: View {
    let music: MusicPlayer

    var body: some View {
        if music.isActive {
            Button { music.showsNowPlaying = true } label: {
                GlassIcon("Now Playing", systemImage: music.isPlaying ? "waveform" : "music.note")
            }
            .glassIconButton()
            .help("Now Playing")
        }
    }
}
