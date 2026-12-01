import Foundation
import MediaCore

/// An in-memory `PlaylistBackend` that behaves as Plex does (docs/plex-api-notes.md, "Playlists"):
/// an item is in a playlist at most once (adding it again is skipped), every edit sets the
/// playlist's `updatedAt` to `now` (whole seconds), smart playlists can't be edited entry by
/// entry, entries come in pages of two, and a missing playlist or entry is `MediaError.notFound`.
///
/// Containers (albums, artists, seasons) add what `contents` says they hold; set it per test.
public final class FakePlaylistServer: PlaylistBackend, @unchecked Sendable {
    public let serverID: String
    public let capabilities = PlaylistCapabilities(allowsDuplicateItems: false, canSetImage: true,
                                                   creatableKinds: [.audio, .video])
    private let lock = NSLock()
    private var _now = Date(timeIntervalSince1970: 1_000_000)
    private var _playlists: [Playlist] = []
    private var _entries: [String: [PlaylistEntry]] = [:]
    private var _contents: [ItemID: [MediaItem]] = [:]
    private var _nextKey = 100
    private var _nextEntry = 1_000
    private var _entryFetches: [PlaylistID] = []
    private var _failNext: Error?
    private var _held = false
    private var _waiters: [CheckedContinuation<Void, Never>] = []
    private var _requests: [String] = []

    public init(serverID: String) {
        self.serverID = serverID
    }

    // MARK: Test controls

    /// The server's clock: what an edit sets `updatedAt` to.
    public var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }

    public func advance(_ seconds: TimeInterval) { lock.withLock { _now += seconds } }

    /// What adding a container adds.
    public func setContents(_ items: [MediaItem], of container: ItemID) {
        lock.withLock { _contents[container] = items }
    }

    /// The playlists whose entries were fetched, in order.
    public var entryFetches: [PlaylistID] { lock.withLock { _entryFetches } }

    /// Edits sent so far, as "add 3 to 101", "move 1002 after 1001 in 101", "remove 1001 from 101"…
    public var requests: [String] { lock.withLock { _requests } }

    /// Edits wait (before doing anything) until `release()`, to look at what's shown meanwhile.
    public func hold() { lock.withLock { _held = true } }

    public func release() {
        let waiters = lock.withLock {
            _held = false
            defer { _waiters = [] }
            return _waiters
        }
        waiters.forEach { $0.resume() }
    }

    private func gate(_ request: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let go = lock.withLock {
                _requests.append(request)
                if _held { _waiters.append(continuation); return false }
                return true
            }
            if go { continuation.resume() }
        }
    }

    /// The next call throws `error`.
    public func failNext(_ error: Error) { lock.withLock { _failNext = error } }

    /// A playlist as another app would make it (no checks), with these items.
    @discardableResult
    public func seed(_ title: String, kind: Playlist.Kind = .audio, smart: Bool = false, items: [MediaItem] = []) -> Playlist {
        lock.withLock {
            let playlist = makePlaylist(title: title, kind: kind, smart: smart)
            _playlists.append(playlist)
            _entries[playlist.id.key] = []
            _ = append(items, to: playlist.id.key)
            return current(playlist.id.key)!
        }
    }

    /// Changes the server's copy without going through the protocol (a smart playlist refilling,
    /// another app editing in the same second).
    public func tamper(_ id: PlaylistID, touch: Bool = true, _ change: (inout [PlaylistEntry]) -> Void) {
        lock.withLock {
            change(&_entries[id.key, default: []])
            refreshCounts(id.key, touch: touch)
        }
    }

    // MARK: PlaylistBackend

    public func playlists() async throws -> [Playlist] {
        try lock.withLock {
            try takeFailure()
            return _playlists
        }
    }

    public func playlist(_ id: PlaylistID) async throws -> Playlist {
        try lock.withLock {
            try takeFailure()
            guard let playlist = current(id.key) else { throw MediaError.notFound }
            return playlist
        }
    }

    public func entries(of id: PlaylistID) -> AsyncThrowingStream<[PlaylistEntry], Error> {
        let result: Result<[PlaylistEntry], Error> = lock.withLock {
            _entryFetches.append(id)
            if let error = _failNext { _failNext = nil; return .failure(error) }
            guard let entries = _entries[id.key] else { return .failure(MediaError.notFound) }
            return .success(entries)
        }
        return AsyncThrowingStream { continuation in
            switch result {
            case let .failure(error):
                continuation.finish(throwing: error)
            case let .success(entries):
                for start in stride(from: 0, to: entries.count, by: 2) {
                    continuation.yield(Array(entries[start..<min(start + 2, entries.count)]))
                }
                continuation.finish()
            }
        }
    }

    public func create(title: String, kind: Playlist.Kind, items: [MediaItem]) async throws -> Playlist {
        await gate("create \(title)")
        return try lock.withLock {
            try takeFailure()
            if title.trimmingCharacters(in: .whitespaces).isEmpty { throw PlaylistRejection.emptyTitle }
            let playlist = makePlaylist(title: title, kind: kind, smart: false)
            for item in items { if let rejection = playlist.rejection(for: item) { throw rejection } }
            _playlists.append(playlist)
            _entries[playlist.id.key] = []
            _ = append(items, to: playlist.id.key)
            return current(playlist.id.key)!
        }
    }

    public func add(_ items: [MediaItem], to playlist: Playlist) async throws -> PlaylistAddResult {
        await gate("add \(items.count) to \(playlist.id.key)")
        return try lock.withLock {
            try takeFailure()
            if items.isEmpty { throw PlaylistRejection.noItems }
            for item in items { if let rejection = playlist.rejection(for: item) { throw rejection } }
            guard current(playlist.id.key) != nil else { throw MediaError.notFound }
            let (requested, added) = append(items, to: playlist.id.key)
            return PlaylistAddResult(playlist: current(playlist.id.key)!, requested: requested, added: added)
        }
    }

    public func move(_ entry: PlaylistEntryID, after: PlaylistEntryID?, in playlist: Playlist) async throws {
        await gate("move \(entry) after \(after?.rawValue ?? "start") in \(playlist.id.key)")
        try lock.withLock {
            try takeFailure()
            if playlist.isSmart { throw PlaylistRejection.smartPlaylist }
            guard let order = _entries[playlist.id.key]?.map(\.id), order.contains(entry),
                  after.map(order.contains) ?? true else { throw MediaError.notFound }
            let moved = PlaylistReorder.apply([PlaylistMove(entry: entry, after: after)], to: order)
            let byID = Dictionary(uniqueKeysWithValues: _entries[playlist.id.key]!.map { ($0.id, $0) })
            _entries[playlist.id.key] = moved.map { byID[$0]! }
            refreshCounts(playlist.id.key, touch: true)
        }
    }

    public func remove(_ entries: [PlaylistEntryID], from playlist: Playlist) async throws {
        await gate("remove \(entries.map(\.rawValue).joined(separator: ",")) from \(playlist.id.key)")
        try lock.withLock {
            try takeFailure()
            if playlist.isSmart { throw PlaylistRejection.smartPlaylist }
            guard _entries[playlist.id.key] != nil else { throw MediaError.notFound }
            _entries[playlist.id.key]!.removeAll { entries.contains($0.id) }
            refreshCounts(playlist.id.key, touch: true)
        }
    }

    public func removeAll(from playlist: Playlist) async throws {
        await gate("removeAll from \(playlist.id.key)")
        try lock.withLock {
            try takeFailure()
            if playlist.isSmart { throw PlaylistRejection.smartPlaylist }
            guard _entries[playlist.id.key] != nil else { throw MediaError.notFound }
            _entries[playlist.id.key] = []
            refreshCounts(playlist.id.key, touch: true)
        }
    }

    public func update(_ id: PlaylistID, title: String?, summary: String?) async throws -> Playlist {
        await gate("update \(id.key)")
        return try lock.withLock {
            try takeFailure()
            guard let index = _playlists.firstIndex(where: { $0.id == id }) else { throw MediaError.notFound }
            if let title {
                if title.trimmingCharacters(in: .whitespaces).isEmpty { throw PlaylistRejection.emptyTitle }
                _playlists[index].title = title
            }
            if let summary { _playlists[index].summary = summary.isEmpty ? nil : summary }
            _playlists[index].updatedAt = _now
            return _playlists[index]
        }
    }

    public func setImage(_ imageData: Data, for id: PlaylistID) async throws {
        await gate("setImage \(id.key)")
        try lock.withLock {
            try takeFailure()
            guard let index = _playlists.firstIndex(where: { $0.id == id }) else { throw MediaError.notFound }
            _playlists[index].image = ImageRef(rawValue: "/playlists/\(id.key)/custom/\(Int(_now.timeIntervalSince1970))")
            _playlists[index].hasCustomImage = true
            _playlists[index].updatedAt = _now
        }
    }

    public func delete(_ id: PlaylistID) async throws {
        await gate("delete \(id.key)")
        try lock.withLock {
            try takeFailure()
            guard _playlists.contains(where: { $0.id == id }) else { throw MediaError.notFound }
            _playlists.removeAll { $0.id == id }
            _entries[id.key] = nil
        }
    }

    // MARK: Internals (called with the lock held)

    private func takeFailure() throws {
        if let error = _failNext {
            _failNext = nil
            throw error
        }
    }

    private func current(_ key: String) -> Playlist? { _playlists.first { $0.id.key == key } }

    private func makePlaylist(title: String, kind: Playlist.Kind, smart: Bool) -> Playlist {
        _nextKey += 1
        return Playlist(id: PlaylistID(serverID: serverID, key: String(_nextKey)), title: title, kind: kind,
                        isSmart: smart, itemCount: 0, addedAt: _now, updatedAt: _now)
    }

    /// Adds the playable items `items` name, skipping ones already there. Returns (requested, added).
    private func append(_ items: [MediaItem], to key: String) -> (Int, Int) {
        let leaves = items.flatMap { item -> [MediaItem] in
            switch item.type {
            case .track, .movie, .episode: [item]
            default: _contents[item.id] ?? []
            }
        }
        var added = 0
        for leaf in leaves where !(_entries[key] ?? []).contains(where: { $0.item.id == leaf.id }) {
            _nextEntry += 1
            _entries[key, default: []].append(PlaylistEntry(id: PlaylistEntryID(rawValue: String(_nextEntry)), item: leaf))
            added += 1
        }
        refreshCounts(key, touch: true)
        return (leaves.count, added)
    }

    private func refreshCounts(_ key: String, touch: Bool) {
        guard let index = _playlists.firstIndex(where: { $0.id.key == key }) else { return }
        let entries = _entries[key] ?? []
        _playlists[index].itemCount = entries.count
        let total = entries.compactMap(\.item.duration).reduce(0, +)
        _playlists[index].duration = entries.isEmpty ? nil : total
        if !_playlists[index].hasCustomImage {
            _playlists[index].image = entries.isEmpty ? nil : ImageRef(rawValue: "/playlists/\(key)/composite/\(Int(_now.timeIntervalSince1970))")
        }
        if touch { _playlists[index].updatedAt = _now }
    }
}
