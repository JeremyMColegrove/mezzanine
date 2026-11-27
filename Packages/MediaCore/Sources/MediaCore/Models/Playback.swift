import Foundation

/// What a player needs to stream one part: the URL plus any headers it must send.
public struct PlaybackSource: Sendable, Equatable {
    public let url: URL
    /// Extra request headers. Empty when the credential is already in the URL.
    public let headers: [String: String]
    /// Ties progress reports to this playback, for backends that track sessions.
    public let playSessionID: String?

    public init(url: URL, headers: [String: String] = [:], playSessionID: String? = nil) {
        self.url = url
        self.headers = headers
        self.playSessionID = playSessionID
    }
}

/// A progress report sent to the server while playing.
public struct PlaybackProgress: Sendable, Equatable {
    public enum State: String, Sendable { case playing, paused, stopped, buffering }

    public let item: ItemID
    public let state: State
    public let position: TimeInterval
    public let duration: TimeInterval
    /// From the `PlaybackSource` being played.
    public let playSessionID: String?

    public init(item: ItemID, state: State, position: TimeInterval, duration: TimeInterval, playSessionID: String? = nil) {
        self.item = item
        self.state = state
        self.position = position
        self.duration = duration
        self.playSessionID = playSessionID
    }
}
