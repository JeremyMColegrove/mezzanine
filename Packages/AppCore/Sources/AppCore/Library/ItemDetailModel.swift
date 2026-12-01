import DesignSystem
import Foundation
import LibraryStore
import MediaCore
import Observation
import os
import PlaybackKit

/// A title page: the cached item at once, then the server's full detail (versions, cast, fresh
/// watch state, so progress made in another app shows here), seasons and episodes for shows, and
/// copies of the same title on other servers.
@MainActor
@Observable
public final class ItemDetailModel {
    /// One copy of the title that can be played: a version on some server.
    public struct Source: Identifiable, Equatable, Sendable {
        public var id: String { "\(item)|\(version.id)" }
        public let item: ItemID
        public let version: MediaVersion
        public let serverName: String
        public var title: String { ItemText.versionTitle(version) }
    }

    public let id: ItemID
    public private(set) var item: MediaItem?
    public private(set) var detail: MediaItemDetail?
    /// Seasons of a show.
    public private(set) var seasons: [MediaItem] = []
    public var selectedSeason: ItemID? {
        didSet { if selectedSeason != oldValue { Task { await loadEpisodes() } } }
    }
    /// Episodes of the selected season (or of this season, for a season page).
    public private(set) var episodes: [MediaItem] = []
    /// Albums of an artist, tracks of an album (music playback comes in M9).
    public private(set) var children: [MediaItem] = []
    /// An album's artist's other albums (from the synced library), newest first.
    public private(set) var moreByArtist: [MediaItem] = []
    /// Every playable copy: this item's versions, then other servers' copies (with their first version).
    public private(set) var sources: [Source] = []
    public var selectedSourceID: String?
    /// Set when the server couldn't be reached: the page shows the cached item meanwhile.
    public private(set) var loadError: AlertContent?
    public private(set) var isLoading = false

    private unowned let library: LibraryModel
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "AppCore.Detail")

    public init(id: ItemID, library: LibraryModel) {
        self.id = id
        self.library = library
    }

    public var selectedSource: Source? {
        sources.first { $0.id == selectedSourceID } ?? sources.first
    }

    public var cast: [Person] { detail?.item.cast ?? item?.cast ?? [] }
    /// Critics' reviews, where the server has them (movies, from Rotten Tomatoes on Plex).
    public var reviews: [Review] { detail?.reviews ?? [] }
    /// Trailers first, then the other extras in the server's order.
    public var extras: [MediaItem] {
        let all = detail?.extras ?? []
        return all.filter { $0.extraKind == .trailer } + all.filter { $0.extraKind != .trailer }
    }
    public var trailer: MediaItem? { extras.first { $0.extraKind == .trailer } }

    /// Waits for the selected season's episodes (the season picker loads them in the background).
    public func ensureEpisodesLoaded() async {
        if episodes.isEmpty { await loadEpisodes() }
    }

    public func imageURL(_ image: ImageRef?, width: Int, height: Int) -> URL? {
        library.imageURL(image, serverID: id.serverID, width: width, height: height)
    }

    // MARK: Loading

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        if let cached = try? await library.store.item(id) { item = cached }
        if item?.type == .show {
            seasons = (try? await library.store.children(of: id)) ?? []
            if selectedSeason == nil { selectedSeason = defaultSeason }
        } else if item?.type == .season {
            episodes = (try? await library.store.children(of: id)) ?? []
        } else if item?.type == .artist || item?.type == .album {
            children = (try? await library.store.children(of: id)) ?? []
        }
        await refreshFromServer()
        if item?.type == .album { await loadMoreByArtist() }
    }

    private func loadMoreByArtist() async {
        guard let artist = item?.parentID else { return }
        let albums = (try? await library.store.children(of: artist)) ?? []
        moreByArtist = albums
            .filter { $0.type == .album && $0.id != id }
            .sorted { ($0.year ?? 0, $0.title) > ($1.year ?? 0, $1.title) }
    }

    /// The server's view: fresh watch state and the full detail.
    public func refreshFromServer() async {
        do {
            let backend = try await library.backend(for: id.serverID)
            let detail = try await backend.itemWithExtras(id)
            self.detail = detail
            library.remember(detail)
            item = detail.item
            loadError = nil
            try? await library.store.updateWatchState(id, playCount: detail.item.playCount,
                                                      resumePosition: detail.item.resumePosition,
                                                      lastPlayedAt: detail.item.lastPlayedAt)
            switch detail.item.type {
            case .show:
                seasons = try await backend.children(of: id).filter { $0.type == .season }
                if selectedSeason == nil || !seasons.contains(where: { $0.id == selectedSeason }) { selectedSeason = defaultSeason }
                else { await loadEpisodes() }
            case .season:
                episodes = try await backend.children(of: id)
            case .artist, .album:
                children = try await backend.children(of: id)
            default:
                break
            }
        } catch {
            Self.logger.info("Detail from the server failed: \(String(describing: error), privacy: .public)")
            loadError = .forError(error, serverName: library.serverName(id.serverID))
        }
        await loadSources()
    }

    private func loadSources() async {
        let item = detail?.item ?? item
        let serverName = library.serverName(id.serverID) ?? ""
        var sources = (item?.media ?? []).map { Source(item: id, version: $0, serverName: serverName) }
        if item?.type == .movie || item?.type == .episode {
            for other in (try? await library.store.otherSources(of: id)) ?? [] {
                for version in other.media {
                    sources.append(Source(item: other.id, version: version, serverName: library.serverName(other.id.serverID) ?? ""))
                }
            }
        }
        self.sources = sources
    }

    private func loadEpisodes() async {
        guard let season = selectedSeason else { return }
        if let cached = try? await library.store.children(of: season), !cached.isEmpty { episodes = cached }
        do {
            let backend = try await library.backend(for: season.serverID)
            let fresh = try await backend.children(of: season)
            if selectedSeason == season { episodes = fresh }
        } catch {
            Self.logger.info("Episodes from the server failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The season with the next episode to watch, else the first.
    private var defaultSeason: ItemID? {
        seasons.first { !ItemText.isWatched($0) && ($0.index ?? 0) > 0 }?.id ?? seasons.first { ($0.index ?? 0) > 0 }?.id ?? seasons.first?.id
    }

    // MARK: Playing

    /// What the main button plays: this movie or episode, or a show's next episode.
    public var playTarget: MediaItem? {
        guard let item = detail?.item ?? item else { return nil }
        switch item.type {
        case .movie, .episode: return item
        case .show, .season: return nextEpisode
        default: return nil
        }
    }

    /// The first episode in progress, else the first unwatched one, of the episodes loaded.
    private var nextEpisode: MediaItem? {
        episodes.first { ($0.resumePosition ?? 0) > 0 && !$0.isWatched } ?? episodes.first { !$0.isWatched } ?? episodes.first
    }

    /// "Resume" when there's a saved position worth resuming, "Play" otherwise.
    public var playButtonTitle: String {
        guard let target = playTarget else { return "Play" }
        let resume = PlaybackSession.resumePosition(for: target)
        if resume > 0 {
            return target.type == .episode && item?.type != .episode ? "Resume \(ItemText.episodeLabel(target))" : "Resume"
        }
        return target.type == .episode && item?.type != .episode ? "Play \(ItemText.episodeLabel(target))" : "Play"
    }

    public func play(fromStart: Bool = false) {
        guard let target = playTarget else { return }
        if target.id == id {
            let source = selectedSource
            library.play(PlayRequest(item: source?.item ?? target.id, versionID: source?.version.id, startAt: fromStart ? 0 : nil))
        } else {
            library.play(PlayRequest(item: target.id, startAt: fromStart ? 0 : nil))
        }
    }

    public func play(episode: MediaItem) {
        library.play(PlayRequest(item: episode.id))
    }

    /// Marks the item watched or unwatched on its server, then refreshes.
    public func setWatched(_ watched: Bool) async {
        do {
            let backend = try await library.backend(for: id.serverID)
            try await backend.markWatched(id, watched: watched)
            if let backend = library.connectedBackend(for: id.serverID) { library.sync.sync(backend) }
            await refreshFromServer()
            library.cacheChanged()
        } catch {
            library.alert = .forError(error, serverName: library.serverName(id.serverID))
        }
    }

    public func setWatched(_ episode: MediaItem, watched: Bool) async {
        do {
            let backend = try await library.backend(for: episode.id.serverID)
            try await backend.markWatched(episode.id, watched: watched)
            await loadEpisodes()
            library.sync.sync(backend)
        } catch {
            library.alert = .forError(error, serverName: library.serverName(episode.id.serverID))
        }
    }
}
