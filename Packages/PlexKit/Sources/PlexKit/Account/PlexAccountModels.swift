import Foundation
import MediaCore

/// A sign-in PIN from `POST /api/v2/pins`. Show `code` to the user until `expiresAt`.
struct PlexPin: Sendable, Equatable, Decodable {
    let id: Int
    let code: String
    let expiresAt: Date
    /// Set once the user has entered the code at plex.tv/link.
    let authToken: String?

    var linkCode: LinkCode {
        LinkCode(code: code, expiresAt: expiresAt, url: PlexAccountAPI.linkURL, displayText: PlexAccountAPI.linkDisplayText)
    }
}

/// The signed-in Plex account, from `GET /api/v2/user` (verified against `user.json`).
/// Only fields we need are decoded.
struct PlexUser: Sendable, Equatable, Decodable {
    let id: Int
    let uuid: String
    let username: String
    let title: String?
    let thumb: URL?

    var account: Account {
        Account(backend: .plex, id: String(id), username: username, displayName: title, avatar: thumb)
    }
}
