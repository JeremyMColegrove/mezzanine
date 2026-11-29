import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// The glass panel that drops from the top, as tall as its page. Apple TV (swipe down): Info, and
/// Episodes for a show, under the system's segmented control. Mac and iPhone (↓, or the Episodes
/// button): the same pages under text tabs. Choices (subtitles, audio, quality, sync) are never
/// here: they're menus on the player's glass buttons. The video keeps playing behind it.
struct PlayerPanel: View {
    enum Tab: Hashable {
        case info, episodes
    }

    let model: PlayerModel
    @Binding var tab: Tab
    let close: () -> Void
    @Environment(\.metrics) private var metrics
    /// Apple TV: the tabs (or, with one page, the page) take focus as the panel opens, so left and
    /// right move between tabs instead of seeking the video behind.
    @FocusState private var headerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: metrics.rowSpacing * 0.5) {
                header
                page
            }
            .padding(metrics.layout == .tv ? 36 : 20)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .glassSurface(in: RoundedRectangle(cornerRadius: metrics.layout == .tv ? 40 : 26))
            .padding(.horizontal, metrics.screenMargin)
            .padding(.top, PlatformActions.hasWindows ? 44 : metrics.screenMarginVertical * 0.7)
            Spacer(minLength: 0)
        }
        #if os(tvOS)
        .defaultFocus($headerFocused, true)
        .onAppear { headerFocused = true }
        .onExitCommand(perform: close)
        #else
        .background(Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture(perform: close))
        #endif
    }

    @ViewBuilder
    private var header: some View {
        #if os(tvOS)
        if tabs.count > 1 {
            // The system's control: glass, focus and "select on focus" as the TV app's own tabs.
            Picker("Page", selection: $tab) {
                ForEach(tabs, id: \.self) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .focused($headerFocused)
            // Up from the tabs (nothing above them) closes the panel. Only here: on the whole
            // panel it caught every up press, so moving up inside a page closed it.
            .onMoveCommand { if $0 == .up { close() } }
        }
        #else
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { entry in
                PanelTab(title: title(entry), selected: entry == tab) { tab = entry }
            }
            Spacer(minLength: 0)
            Button(action: close) { GlassIcon("Close", systemImage: "xmark") }
                .glassIconButton()
        }
        #endif
    }

    @ViewBuilder
    private var page: some View {
        switch tab {
        case .info:
            #if os(tvOS)
            if tabs.count == 1 {
                // A film: the page is all there is, so it holds focus and up closes.
                InfoTab(model: model)
                    .focused($headerFocused)
                    .onMoveCommand { if $0 == .up { close() } }
            } else {
                InfoTab(model: model)
            }
            #else
            InfoTab(model: model)
            #endif
        case .episodes:
            EpisodesTab(model: model, close: close)
        }
    }

    private var tabs: [Tab] {
        model.item?.type == .episode ? [.info, .episodes] : [.info]
    }

    private func title(_ tab: Tab) -> String {
        switch tab {
        case .info: "Info"
        case .episodes: "Episodes"
        }
    }
}

/// A text tab; the selected one sits on a soft fill. Plain buttons, so focus looks like the system's.
private struct PanelTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.metrics) private var metrics

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: metrics.headlineSize, weight: .semibold))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, metrics.headlineSize * 0.8)
                .padding(.vertical, metrics.headlineSize * 0.35)
                .background {
                    if selected { Capsule().fill(.primary.opacity(0.14)) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct InfoTab: View {
    let model: PlayerModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics

    var body: some View {
        if let item = model.item {
            HStack(alignment: .top, spacing: metrics.cardSpacing) {
                CardArtwork(imageURL: library.imageURL(item.type == .episode ? item.grandparentImage : item.primaryImage,
                                                       serverID: item.id.serverID, width: metrics.pixels(300), height: metrics.pixels(450)),
                            aspectRatio: Theme.posterAspectRatio, maxPixelSize: 450)
                    .frame(width: metrics.posterWidth * 0.8)
                VStack(alignment: .leading, spacing: metrics.captionSize * 0.6) {
                    Text(item.type == .episode ? ItemText.episodeLabel(item, includeTitle: true) : item.title)
                        .font(.system(size: metrics.headlineSize, weight: .semibold))
                    Text((ItemText.metadataLine(item) + ItemText.titleBadges(item)).joined(separator: "  ·  "))
                        .font(.system(size: metrics.captionSize))
                        .foregroundStyle(.secondary)
                    if let summary = item.summary {
                        Text(summary)
                            .font(.system(size: metrics.bodySize))
                            .foregroundStyle(.secondary)
                            .lineLimit(metrics.layout == .tv ? 6 : 5)
                    }
                }
                Spacer(minLength: 0)
            }
            #if os(tvOS)
            .focusable()
            #endif
        }
    }
}

/// The rest of this season: pick one to play it now.
private struct EpisodesTab: View {
    let model: PlayerModel
    let close: () -> Void
    @Environment(LibraryModel.self) private var library
    @Environment(\.metrics) private var metrics
    @State private var episodes: [MediaItem] = []

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: metrics.cardSpacing) {
                ForEach(episodes) { episode in
                    Button {
                        close()
                        library.play(PlayRequest(item: episode.id))
                    } label: {
                        LandscapeCard(title: "\(episode.index.map { "\($0). " } ?? "")\(episode.title)",
                                      caption: episode.id == model.item?.id ? "Playing" : ItemText.remaining(episode) ?? ItemText.runtime(episode.duration),
                                      imageURL: library.imageURL(episode.primaryImage, serverID: episode.id.serverID, width: metrics.pixels(640), height: metrics.pixels(360)),
                                      progress: episode.isWatched ? nil : ItemText.progress(episode), watched: episode.isWatched)
                    }
                    .buttonStyle(TileButtonStyle())
                    .frame(width: metrics.landscapeCardWidth * 0.85)
                    .disabled(episode.id == model.item?.id)
                }
            }
            .padding(.vertical, metrics.layout == .tv ? 20 : 6)
        }
        .scrollClipDisabled()
        .task(id: model.item?.parentID) {
            guard let season = model.item?.parentID else { return }
            episodes = (try? await library.store.children(of: season)) ?? []
            if let backend = try? await library.backend(for: season.serverID), let fresh = try? await backend.children(of: season) {
                episodes = fresh
            }
        }
    }
}
