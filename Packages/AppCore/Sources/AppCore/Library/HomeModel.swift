import Foundation
import LibraryStore
import MediaCore
import Observation
import os

/// The Home screen: a few featured titles for the hero, then rows the cache can answer on its
/// own (no server round trip, so Home shows at once, offline too). M7 adds more rows to the same
/// layout.
@MainActor
@Observable
public final class HomeModel {
    public struct Row: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable {
            case continueWatching, upNext, recentlyAddedMovies, recentlyAddedShows
        }

        public enum Style: Sendable {
            /// 16:9 stills with progress: choosing one plays it.
            case landscape
            /// Posters: choosing one opens its page.
            case poster
        }

        public var id: Kind { kind }
        public let kind: Kind
        public let title: String
        public let style: Style
        public let items: [MediaItem]
    }

    /// Featured titles, in order; the hero cycles through them.
    public private(set) var featured: [MediaItem] = []
    public private(set) var rows: [Row] = []
    public private(set) var hasLoaded = false

    private let store: LibraryStore
    private let now: @Sendable () -> Date
    private var generation = 0
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore.Home")

    /// Up Next only counts shows played this recently.
    static let upNextWindow: TimeInterval = 60 * 24 * 3600
    static let rowLength = 24
    static let featuredCount = 6

    public init(store: LibraryStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    public convenience init(library: LibraryModel) {
        self.init(store: library.store)
    }

    /// Reads every row again (call on appear and whenever `LibraryModel.revision` changes).
    public func reload() async {
        generation += 1
        let generation = generation
        do {
            async let continueWatching = continueWatching()
            async let upNext = store.upNext(since: now().addingTimeInterval(-Self.upNextWindow), limit: Self.rowLength)
            async let movies = recentlyAdded(.movie)
            async let shows = recentlyAddedShows()
            let (watching, next, newMovies, newShows) = try await (continueWatching, upNext, movies, shows)
            guard generation == self.generation else { return }
            let newRows = [
                Row(kind: .continueWatching, title: "Continue Watching", style: .landscape, items: watching),
                Row(kind: .upNext, title: "Up Next", style: .landscape, items: next),
                Row(kind: .recentlyAddedMovies, title: "Recently Added Movies", style: .poster, items: newMovies),
                Row(kind: .recentlyAddedShows, title: "New Episodes", style: .poster, items: newShows),
            ].filter { !$0.items.isEmpty }
            let newFeatured = Self.pickFeatured(from: newMovies + newShows, excluding: Set(watching.map(\.id)))
            // Assign only what changed: every assignment redraws Home, and most syncs change nothing here.
            if newRows != rows { rows = newRows }
            if newFeatured != featured { featured = newFeatured }
            if !hasLoaded { hasLoaded = true }
        } catch {
            Self.logger.error("Couldn't read Home rows: \(String(describing: error), privacy: .public)")
            if !hasLoaded { hasLoaded = true }
        }
    }

    // MARK: Rows

    private func continueWatching() async throws -> [MediaItem] {
        var filter = LibraryFilter()
        filter.types = [.movie, .episode]
        filter.watch = .inProgress
        filter.sort = LibrarySort(.lastPlayedAt, ascending: false)
        return Self.dedupe(try await store.items(matching: filter, limit: Self.rowLength))
    }

    private func recentlyAdded(_ type: ItemType) async throws -> [MediaItem] {
        var filter = LibraryFilter()
        filter.types = [type]
        filter.sort = LibrarySort(.addedAt, ascending: false)
        return Self.dedupe(try await store.items(matching: filter, limit: Self.rowLength * 2)).prefix(Self.rowLength).map(\.self)
    }

    /// Shows with the newest episodes, newest first.
    private func recentlyAddedShows() async throws -> [MediaItem] {
        Self.dedupe(try await store.recentlyAddedShows(limit: Self.rowLength * 2)).prefix(Self.rowLength).map(\.self)
    }

    /// Unwatched titles with a backdrop, those with a title logo first; never one already in Continue Watching.
    static func pickFeatured(from candidates: [MediaItem], excluding: Set<ItemID>) -> [MediaItem] {
        let usable = candidates.filter { item in
            item.backdrop != nil && !excluding.contains(item.id) && !ItemText.isWatched(item)
        }
        let withLogo = usable.filter { $0.logo != nil }
        let withoutLogo = usable.filter { $0.logo == nil }
        // Interleave movies and shows (they arrive grouped), keeping each list's order.
        return Array(interleave(withLogo).prefix(featuredCount) + interleave(withoutLogo)).prefix(featuredCount).map(\.self)
    }

    private static func interleave(_ items: [MediaItem]) -> [MediaItem] {
        let movies = items.filter { $0.type != .show }, shows = items.filter { $0.type == .show }
        var result: [MediaItem] = []
        for index in 0..<max(movies.count, shows.count) {
            if index < movies.count { result.append(movies[index]) }
            if index < shows.count { result.append(shows[index]) }
        }
        return result
    }

    /// The same title on two servers shows once (as in browsing).
    static func dedupe(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter { item in
            let keys = BrowseModel.matchKeys(item)
            defer { seen.formUnion(keys) }
            return keys.isDisjoint(with: seen)
        }
    }
}
