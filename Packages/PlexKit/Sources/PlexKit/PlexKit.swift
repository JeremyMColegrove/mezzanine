import MediaCore

public extension BackendKind {
    static let plex = BackendKind(rawValue: "plex")
}

extension ExternalID.Provider {
    /// Plex's own agent ID ("plex://movie/5d77…"): shared by the same title on any Plex server.
    static let plex = Self(rawValue: "plex")
}
