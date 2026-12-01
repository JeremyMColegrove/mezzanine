import Foundation
import MediaCore

/// Playlists sync with their server's libraries (decisions.md, "Playlists: the local copy"): list
/// them all, fetch the entries of those that changed, delete those that are gone.
extension LibrarySync {
    /// Fetches one playlist's fields and entries now, whatever the last sync saw: for opening a
    /// smart playlist, which the server refills without saying it changed. Returns the entries
    /// (also when an edit made here meanwhile kept them from being saved). A playlist the server
    /// no longer has is deleted here, and `MediaError.notFound` thrown.
    public func refreshEntries(of id: PlaylistID, backend: any PlaylistBackend) async throws -> [PlaylistEntry] {
        let started = now()
        let playlist: Playlist
        do {
            playlist = try await backend.playlist(id)
        } catch MediaError.notFound {
            try await store.deletePlaylist(id)
            throw MediaError.notFound
        }
        _ = try await store.savePlaylistListing([playlist], serverID: id.serverID, listedAt: started, removingOthers: false)
        let entries = try await Self.fetchEntries(of: id, backend: backend)
        _ = try await store.saveFetchedEntries(entries, of: playlist, fetchStarted: started)
        return entries
    }

    /// Never throws for the server's sake (the libraries are synced either way; the next sync tries
    /// again), only when cancelled.
    static func syncPlaylists(_ backend: any PlaylistBackend, serverID: String, store: LibraryStore,
                              now: @Sendable () -> Date) async throws -> SyncReport.Playlists? {
        do {
            let listedAt = now()
            let playlists = try await backend.playlists()
            var report = SyncReport.Playlists(listed: playlists.count)
            let (stale, removed) = try await store.savePlaylistListing(playlists, serverID: serverID, listedAt: listedAt)
            report.removed = removed
            for playlist in stale {
                try Task.checkCancellation()
                let started = now()
                let entries: [PlaylistEntry]
                do {
                    entries = try await fetchEntries(of: playlist.id, backend: backend)
                } catch MediaError.notFound {
                    continue // Deleted since the listing; the next listing drops it.
                }
                if try await store.saveFetchedEntries(entries, of: playlist, fetchStarted: started) {
                    report.fetched += 1
                } else {
                    report.skipped += 1
                }
            }
            return report
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            LibraryStore.logger.error("Playlists of \(serverID, privacy: .private) not synced: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    static func fetchEntries(of id: PlaylistID, backend: any PlaylistBackend) async throws -> [PlaylistEntry] {
        var entries: [PlaylistEntry] = []
        for try await page in backend.entries(of: id) { entries += page }
        return entries
    }
}
