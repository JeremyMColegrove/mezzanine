import Foundation

/// Everything the app needs from one media server. `PlexServerAPI` talks to Plex; other modules
/// depend on this protocol so tests can use fakes.
public protocol MediaServerBackend: Sendable {
    var serverID: String { get }
    func libraries() async throws -> [Library]
    /// Pages through a library. `type` defaults to the library's own type (movies, shows, artists).
    /// `updatedSince` limits to items changed at or after that time (for incremental sync).
    func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error>
    func item(_ id: ItemID) async throws -> MediaItemDetail
    /// Seasons of a show, episodes of a season, albums of an artist, tracks of an album.
    func children(of id: ItemID) async throws -> [MediaItem]
    /// A resized image. `path` is an item's `thumb`/`art`; absolute URLs (e.g. cast photos hosted
    /// by plex.tv) are returned unchanged and never get the server token.
    func imageURL(for path: String, width: Int, height: Int) -> URL?
    /// A URL a player can stream directly (the token is in the query).
    func directPlayURL(for part: MediaPart) -> URL?
    /// Download URL for a sidecar subtitle stream (`stream.isExternal`).
    func subtitleURL(for stream: MediaStream) -> URL?
    func reportTimeline(_ event: TimelineEvent) async throws
    func markWatched(_ id: ItemID, watched: Bool) async throws
}
