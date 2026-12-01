import Foundation
import MediaCore
import MediaCoreTestSupport
@testable import LibraryStore

let serverA = "server-a"
let serverB = "server-b"

extension Library {
    static func movies(_ serverID: String = serverA, id: String = "1") -> Library {
        Library(id: id, serverID: serverID, title: "Movies", type: .movie, updatedAt: nil)
    }

    static func shows(_ serverID: String = serverA, id: String = "2") -> Library {
        Library(id: id, serverID: serverID, title: "TV Shows", type: .show, updatedAt: nil)
    }

    static func music(_ serverID: String = serverA, id: String = "3") -> Library {
        Library(id: id, serverID: serverID, title: "Music", type: .artist, updatedAt: nil)
    }
}

/// Builds test items with only the fields a test cares about.
enum Make {
    static func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

    static func version(width: Int = 1920, height: Int = 1080, range: DynamicRange? = .sdr, audio: String = "aac",
                        atmos: Bool = false, id: String = "v1") -> MediaVersion {
        var version = MediaVersion(id: id)
        version.width = width
        version.height = height
        version.videoCodec = "hevc"
        version.audioCodec = audio
        version.dynamicRange = range
        version.isAtmos = atmos
        return version
    }

    static func movie(_ key: String, _ title: String, server: String = serverA, year: Int? = 2000,
                      updated: TimeInterval = 1_000, configure: (inout MediaItem) -> Void = { _ in }) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: server, key: key), type: .movie, title: title)
        item.year = year
        item.updatedAt = date(updated)
        item.addedAt = date(updated)
        item.duration = 6_000
        item.media = [version()]
        configure(&item)
        return item
    }

    static func show(_ key: String, _ title: String, server: String = serverA, leaves: Int = 2, viewed: Int = 0) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: server, key: key), type: .show, title: title)
        item.leafCount = leaves
        item.viewedLeafCount = viewed
        item.updatedAt = date(1_000)
        return item
    }

    static func season(_ key: String, show: String, index: Int, server: String = serverA) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: server, key: key), type: .season, title: "Season \(index)")
        item.index = index
        item.parentID = ItemID(serverID: server, key: show)
        item.updatedAt = date(1_000)
        return item
    }

    static func episode(_ key: String, _ title: String, show: String, season: String, index: Int,
                        server: String = serverA, version: MediaVersion = Make.version()) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: server, key: key), type: .episode, title: title)
        item.index = index
        item.parentIndex = 1
        item.parentID = ItemID(serverID: server, key: season)
        item.grandparentID = ItemID(serverID: server, key: show)
        item.updatedAt = date(1_000)
        item.media = [version]
        return item
    }
}

extension LibraryStore {
    /// Saves items straight into a fresh library (no sync), for query tests.
    static func with(_ items: [MediaItem], libraries: [Library] = [.movies()]) async throws -> LibraryStore {
        let store = try LibraryStore.inMemory()
        for (serverID, libraries) in Dictionary(grouping: libraries, by: \.serverID) {
            try await store.saveLibraries(libraries, serverID: serverID)
        }
        for library in libraries {
            let mine = items.filter { item in
                guard item.id.serverID == library.serverID else { return false }
                return LibrarySync.itemTypes(for: library.type).contains(item.type)
            }
            try await store.upsert(mine, in: library)
        }
        return store
    }

    func keys(_ filter: LibraryFilter, limit: Int = 100) async throws -> [String] {
        try await items(matching: filter, limit: limit).map(\.id.key)
    }
}

/// An in-memory server. Listings honour `updatedSince` the way the Plex backend does (metadata or
/// watch-state change at or after it) and come in pages of two.
final class FakeBackend: MediaServerBackend, @unchecked Sendable {
    let serverID: String
    private let lock = NSLock()
    private var _libraries: [Library]
    private var _items: [String: [MediaItem]] = [:]
    private var _listings: [(type: ItemType, since: Date?)] = []
    /// Delay per page, to keep a sync running while a test starts another.
    var pageDelay: Duration = .zero
    var failListing = false
    /// Its playlists; nil for a server without any.
    var playlistServer: FakePlaylistServer?
    var playlists: (any PlaylistBackend)? { playlistServer }

    init(serverID: String = serverA, libraries: [Library]) {
        self.serverID = serverID
        _libraries = libraries
    }

    private func key(_ library: Library, _ type: ItemType) -> String { "\(library.id)/\(type.rawValue)" }

    func set(_ items: [MediaItem], in library: Library, type: ItemType) {
        lock.withLock { _items[key(library, type)] = items }
    }

    func update(in library: Library, type: ItemType, _ change: (inout [MediaItem]) -> Void) {
        lock.withLock { change(&_items[key(library, type), default: []]) }
    }

    func setLibraries(_ libraries: [Library]) { lock.withLock { _libraries = libraries } }
    var listings: [(type: ItemType, since: Date?)] { lock.withLock { _listings } }

    func libraries() async throws -> [Library] { lock.withLock { _libraries } }

    func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error> {
        let type = type ?? library.type
        let (all, fail, delay) = lock.withLock { () -> ([MediaItem], Bool, Duration) in
            _listings.append((type, updatedSince))
            return (_items[key(library, type)] ?? [], failListing, pageDelay)
        }
        let items = all.filter { item in
            guard let since = updatedSince else { return true }
            return [item.updatedAt, item.lastPlayedAt].compactMap(\.self).contains { $0 >= since }
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                if fail { continuation.finish(throwing: MediaError.serverUnreachable); return }
                for start in stride(from: 0, to: items.count, by: 2) {
                    if delay != .zero { try? await Task.sleep(for: delay) }
                    continuation.yield(Array(items[start..<min(start + 2, items.count)]))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func itemCount(in library: Library, type: ItemType?) async throws -> Int {
        lock.withLock { _items[key(library, type ?? library.type)]?.count ?? 0 }
    }

    func item(_ id: ItemID) async throws -> MediaItemDetail { throw MediaError.notFound }
    func children(of id: ItemID) async throws -> [MediaItem] { [] }
    func imageURL(for image: ImageRef, width: Int, height: Int) -> URL? { nil }
    func playbackSource(for part: MediaPart) async throws -> PlaybackSource { throw MediaError.notFound }
    func subtitleURL(for stream: MediaStream) -> URL? { nil }
    func reportProgress(_ progress: PlaybackProgress) async throws {}
    func markWatched(_ id: ItemID, watched: Bool) async throws {}
}
