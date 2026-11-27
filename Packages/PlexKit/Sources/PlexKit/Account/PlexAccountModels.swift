import Foundation

/// A sign-in PIN from `POST /api/v2/pins`. Show `code` to the user until `expiresAt`.
public struct PlexPin: Sendable, Equatable, Decodable {
    public let id: Int
    public let code: String
    public let expiresAt: Date
    /// Set once the user has entered the code at plex.tv/link.
    public let authToken: String?

    public init(id: Int, code: String, expiresAt: Date, authToken: String?) {
        self.id = id
        self.code = code
        self.expiresAt = expiresAt
        self.authToken = authToken
    }
}

/// The signed-in Plex account, from `GET /api/v2/user`.
///
/// Only fields we need are decoded. Not yet verified against a recorded response:
/// the integration tests record `user.json` (RECORD=1); check these names against it.
public struct PlexUser: Sendable, Equatable, Codable {
    public let id: Int
    public let uuid: String
    public let username: String
    public let title: String?
    public let thumb: URL?

    public init(id: Int, uuid: String, username: String, title: String?, thumb: URL?) {
        self.id = id
        self.uuid = uuid
        self.username = username
        self.title = title
        self.thumb = thumb
    }

    /// The name to show in the UI.
    public var displayName: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? username }
}

/// The result of signing in: the account token and who it belongs to.
public struct AuthSession: Sendable, Equatable {
    public let token: String
    public let user: PlexUser

    public init(token: String, user: PlexUser) {
        self.token = token
        self.user = user
    }
}
