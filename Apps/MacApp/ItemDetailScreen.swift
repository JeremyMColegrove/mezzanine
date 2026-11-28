import AppCore
import DesignSystem
import MediaCore
import SwiftUI

/// A title page: backdrop, poster, metadata, play/resume, versions, summary, seasons and
/// episodes, cast.
struct ItemDetailScreen: View {
    @State var model: ItemDetailModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let item = model.detail?.item ?? model.item {
                    if let summary = item.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.body)
                            .frame(maxWidth: 760, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(.horizontal, 32)
                    }
                    if item.type == .show || item.type == .season {
                        EpisodesSection(model: model, showsSeasonPicker: item.type == .show)
                    }
                    if item.type == .artist || item.type == .album {
                        ChildrenSection(items: model.children, isAlbumList: item.type == .artist)
                    }
                    CreditsSection(item: item, cast: model.cast)
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .navigationTitle(model.item?.title ?? "")
        .task { await model.load() }
        .task(id: library.revision) { if model.item != nil { await model.refreshFromServer() } }
        .overlay {
            if model.item == nil && model.detail == nil {
                if model.isLoading { ProgressView() } else if let error = model.loadError {
                    ContentUnavailableView {
                        Label(error.title, systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error.message)
                    } actions: {
                        Button("Try Again") { Task { await model.load() } }
                    }
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let item = model.detail?.item ?? model.item
        return ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: 440)
                .overlay {
                    RemoteImage(url: model.imageURL(item?.backdrop, width: 1920, height: 1080), maxPixelSize: 1920) {
                        Rectangle().fill(.quaternary)
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(colors: [.clear, Color(nsColor: .windowBackgroundColor).opacity(0.85), Color(nsColor: .windowBackgroundColor)],
                                   startPoint: .top, endPoint: .bottom)
                }
            HStack(alignment: .bottom, spacing: 28) {
                Color.clear
                    .frame(width: 190)
                    .aspectRatio(item?.type == .artist || item?.type == .album ? 1 : Theme.posterAspectRatio, contentMode: .fit)
                    .overlay { RemoteImage(url: model.imageURL(item?.primaryImage, width: 380, height: 570), maxPixelSize: 600) }
                    .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius))
                    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    if let item {
                        if item.type == .season, let show = item.parentTitle {
                            Text(show).font(.title3).foregroundStyle(.secondary)
                        }
                        Text(item.title)
                            .font(.system(size: 38, weight: .bold))
                            .lineLimit(2)
                        MetadataLine(item: item)
                        if let source = model.selectedSource {
                            HStack(spacing: 6) {
                                ForEach(ItemText.badges(source.version), id: \.self) { MediaBadge($0) }
                            }
                        }
                    }
                    PlayButtons(model: model)
                    if let error = model.loadError, model.item != nil {
                        Label(error.message, systemImage: "wifi.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 32)
        }
    }
}

private struct MetadataLine: View {
    let item: MediaItem

    var body: some View {
        let parts: [String] = [
            item.year.map(String.init),
            item.contentRating,
            item.type == .show ? item.childCount.map { $0 == 1 ? "1 Season" : "\($0) Seasons" } : ItemText.runtime(item.duration),
            item.audienceRating.map { String(format: "★ %.1f", $0) },
            item.genres.prefix(3).joined(separator: ", "),
        ].compactMap { $0?.isEmpty == false ? $0 : nil }
        Text(parts.joined(separator: "  ·  "))
            .font(.callout)
            .foregroundStyle(.secondary)
    }
}

private struct PlayButtons: View {
    @Bindable var model: ItemDetailModel

    var body: some View {
        HStack(spacing: 12) {
            if let target = model.playTarget {
                Button {
                    model.play()
                } label: {
                    Label(model.playButtonTitle, systemImage: "play.fill")
                        .frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

                if (target.resumePosition ?? 0) > 0 && !target.isWatched {
                    Button {
                        model.play(fromStart: true)
                    } label: {
                        Label("From Beginning", systemImage: "backward.end.fill")
                    }
                    .controlSize(.large)
                }
            }

            if model.sources.count > 1 {
                Picker("Version", selection: Binding(
                    get: { model.selectedSource?.id ?? "" },
                    set: { model.selectedSourceID = $0 }
                )) {
                    ForEach(model.sources) { source in
                        Text(model.sources.contains { $0.serverName != source.serverName }
                             ? "\(source.title) — \(source.serverName)" : source.title)
                            .tag(source.id)
                    }
                }
                .frame(maxWidth: 360)
                .controlSize(.large)
            }

            if let item = model.detail?.item ?? model.item, [.movie, .episode, .show, .season].contains(item.type) {
                let watched = ItemText.isWatched(item)
                Button {
                    Task { await model.setWatched(!watched) }
                } label: {
                    Label(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
                }
                .controlSize(.large)
                .help(watched ? "Mark as unwatched" : "Mark as watched")
            }
        }
        .padding(.top, 4)
    }
}

// MARK: Seasons and episodes

private struct EpisodesSection: View {
    @Bindable var model: ItemDetailModel
    let showsSeasonPicker: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showsSeasonPicker && !model.seasons.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.seasons) { season in
                            let selected = model.selectedSeason == season.id
                            Button(season.title) { model.selectedSeason = season.id }
                                .buttonStyle(.bordered)
                                .tint(selected ? Theme.accent : nil)
                                .fontWeight(selected ? .semibold : .regular)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 32)
                }
            }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(model.episodes) { episode in
                    EpisodeRow(episode: episode, model: model)
                }
            }
            .padding(.horizontal, 32)
        }
    }
}

private struct EpisodeRow: View {
    let episode: MediaItem
    let model: ItemDetailModel
    @Environment(LibraryModel.self) private var library

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Button {
                model.play(episode: episode)
            } label: {
                HStack(alignment: .top, spacing: 16) {
                    Color.clear
                        .frame(width: 220)
                        .aspectRatio(Theme.landscapeAspectRatio, contentMode: .fit)
                        .overlay {
                            RemoteImage(url: library.imageURL(episode.primaryImage, serverID: episode.id.serverID, width: 440, height: 248),
                                        maxPixelSize: 440, systemImage: "tv")
                        }
                        .overlay(alignment: .bottom) {
                            if let progress = ItemText.progress(episode), !episode.isWatched { WatchProgressBar(progress).padding(6) }
                        }
                        .overlay(alignment: .topTrailing) {
                            if !episode.isWatched && ItemText.progress(episode) == nil { UnwatchedMark().padding(6) }
                        }
                        .overlay {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 34))
                                .foregroundStyle(.white.opacity(0.9))
                                .shadow(radius: 4)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(episode.index.map { "\($0). " } ?? "")\(episode.title)")
                            .font(.headline)
                        Text([ItemText.runtime(episode.duration), ItemText.remaining(episode),
                              episode.releaseDate.map { $0.description }].compactMap(\.self).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let summary = episode.summary {
                            Text(summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityLabel("Play \(ItemText.episodeLabel(episode, includeTitle: true))")

            Menu {
                Button(episode.isWatched ? "Mark Unwatched" : "Mark Watched") {
                    Task { await model.setWatched(episode, watched: !episode.isWatched) }
                }
                Button("Play from Beginning") {
                    library.play(PlayRequest(item: episode.id, startAt: 0))
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More for \(episode.title)")
        }
    }
}

private struct ChildrenSection: View {
    let items: [MediaItem]
    let isAlbumList: Bool

    var body: some View {
        if isAlbumList {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 22)], spacing: 22) {
                ForEach(items) { album in
                    NavigationLink(value: Route.item(album.id)) { ItemPoster(item: album) }
                        .buttonStyle(CardButtonStyle())
                }
            }
            .padding(.horizontal, 32)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { track in
                    HStack {
                        Text(track.index.map(String.init) ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
                        Text(track.title)
                        Spacer()
                        Text(ItemText.clock(track.duration ?? 0)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                Text("Music playback comes in a later version.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 8)
            }
            .frame(maxWidth: 700)
            .padding(.horizontal, 32)
        }
    }
}

// MARK: Credits

private struct CreditsSection: View {
    let item: MediaItem
    let cast: [Person]
    @Environment(LibraryModel.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !item.directors.isEmpty || !item.writers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !item.directors.isEmpty { PeopleLine(label: "Directed by", names: item.directors) }
                    if !item.writers.isEmpty { PeopleLine(label: "Written by", names: item.writers) }
                }
                .padding(.horizontal, 32)
            }
            if !cast.isEmpty {
                Text("Cast").font(.title3.bold()).padding(.horizontal, 32)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(Array(cast.enumerated()), id: \.offset) { _, person in
                            NavigationLink(value: Route.person(person.name)) {
                                VStack(spacing: 6) {
                                    Color.clear
                                        .frame(width: 96, height: 96)
                                        .overlay {
                                            RemoteImage(url: library.imageURL(person.image, serverID: item.id.serverID, width: 192, height: 192),
                                                        maxPixelSize: 192, systemImage: "person.fill")
                                        }
                                        .clipShape(Circle())
                                    Text(person.name).font(.caption.weight(.medium)).lineLimit(1)
                                    if let role = person.role {
                                        Text(role).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                .frame(width: 110)
                            }
                            .buttonStyle(CardButtonStyle())
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 6)
                }
            }
        }
    }
}

private struct PeopleLine: View {
    let label: String
    let names: [String]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            ForEach(names, id: \.self) { name in
                NavigationLink(name, value: Route.person(name))
                    .buttonStyle(.link)
            }
        }
        .font(.callout)
    }
}
