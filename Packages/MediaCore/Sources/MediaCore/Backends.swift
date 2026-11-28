import Foundation

/// Signs in to one backend and finds its servers. One implementation per backend
/// (`PlexAccountProvider`; a Jellyfin provider would sign in to one server with Quick Connect).
/// AppCore uses only this protocol; the concrete provider is chosen in its composition root.
public protocol AccountProvider: Sendable {
    var backend: BackendKind { get }
    /// The service's name for the UI, e.g. "Plex" in "Sign in with Plex".
    var displayName: String { get }
    /// Runs a link-code sign-in. Cancel by dropping the stream.
    func signIn() -> AsyncThrowingStream<SignInEvent, Error>
    /// Re-checks a saved session and returns the up-to-date account.
    /// Throws `MediaError.unauthorized` when the sign-in is no longer valid.
    func refresh(_ session: AccountSession) async throws -> Account
    /// Every server the account can use.
    func servers(for session: AccountSession) async throws -> [MediaServer]
    /// Chooses a working connection to `server` and returns a client for it.
    func connect(to server: MediaServer, session: AccountSession) async throws -> any MediaServerBackend
}

/// Everything the app needs from one media server. All values are in MediaCore's units:
/// seconds (`TimeInterval`), `Date`, and opaque keys the backend issued.
public protocol MediaServerBackend: Sendable {
    var serverID: String { get }
    /// Local, remote or relay, for the stats overlay; nil when the backend doesn't say.
    var connectionKind: ServerConnection.Kind? { get }
    func libraries() async throws -> [Library]
    /// Pages through a library. `type` nil means the library's own type (movies, shows, artists).
    /// `updatedSince` limits to items whose metadata or watch state changed at or after that time
    /// (for incremental sync), in the server's clock. An item may be yielded more than once.
    func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error>
    /// How many items of `type` (nil: the library's own type) the library holds, without listing them.
    /// Sync compares it with the cache to notice deletions.
    func itemCount(in library: Library, type: ItemType?) async throws -> Int
    func item(_ id: ItemID) async throws -> MediaItemDetail
    /// Seasons of a show, episodes of a season, albums of an artist, tracks of an album.
    func children(of id: ItemID) async throws -> [MediaItem]
    /// A resized image. May carry a credential in the query: never log it.
    func imageURL(for image: ImageRef, width: Int, height: Int) -> URL?
    /// Checks the server will stream `part` to us, then returns what a player needs. Refusals
    /// surface here as typed errors (e.g. `remoteStreamingNotAllowed`), not as a silent player failure.
    func playbackSource(for part: MediaPart) async throws -> PlaybackSource
    /// Download URL for a sidecar subtitle (`stream.isExternal`); nil for embedded streams.
    func subtitleURL(for stream: MediaStream) -> URL?
    func reportProgress(_ progress: PlaybackProgress) async throws
    func markWatched(_ id: ItemID, watched: Bool) async throws
}

public extension MediaServerBackend {
    var connectionKind: ServerConnection.Kind? { nil }

    func items(in library: Library) -> AsyncThrowingStream<[MediaItem], Error> {
        items(in: library, type: nil, updatedSince: nil)
    }

    func items(in library: Library, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error> {
        items(in: library, type: nil, updatedSince: updatedSince)
    }
}
