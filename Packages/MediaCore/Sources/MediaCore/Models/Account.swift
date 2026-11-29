import Foundation

/// Which backend a server or account belongs to. Each backend module declares its own value
/// (`BackendKind.plex` in PlexKit), so adding a backend never edits this module.
public struct BackendKind: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
}

/// A signed-in user of one backend.
public struct Account: Sendable, Equatable, Codable {
    public let backend: BackendKind
    /// The backend's stable ID for the user.
    public let id: String
    public let username: String
    /// The name to show in the UI.
    public let displayName: String
    public let avatar: URL?

    public init(backend: BackendKind, id: String, username: String, displayName: String? = nil, avatar: URL? = nil) {
        self.backend = backend
        self.id = id
        self.username = username
        self.displayName = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? username
        self.avatar = avatar
    }
}

/// The result of signing in: who, and the credential that proves it.
public struct AccountSession: Sendable, Equatable, Codable {
    public let account: Account
    public let token: String

    public init(account: Account, token: String) {
        self.account = account
        self.token = token
    }
}

/// A short code the user enters on another device to sign in (Plex link codes, Jellyfin Quick Connect).
public struct LinkCode: Sendable, Equatable {
    public let code: String
    /// When the code stops working, if the backend says. A new code arrives before then.
    public let expiresAt: Date?
    /// Where the user enters the code.
    public let url: URL
    /// How to write `url` in instructions, e.g. "plex.tv/link".
    public let displayText: String
    /// The same page with the code already filled in, for a QR code or a browser button; nil
    /// when the service has no such link.
    public let prefilledURL: URL?

    public init(code: String, expiresAt: Date?, url: URL, displayText: String, prefilledURL: URL? = nil) {
        self.code = code
        self.expiresAt = expiresAt
        self.url = url
        self.displayText = displayText
        self.prefilledURL = prefilledURL
    }
}

/// Progress of a link-code sign-in.
public enum SignInEvent: Sendable, Equatable {
    /// Show this code. A new event replaces it when it expires.
    case code(LinkCode)
    /// Finished. The stream ends after this.
    case signedIn(AccountSession)
}

/// Identifies this app and device to servers. Each backend formats it into its own headers.
public struct ClientInfo: Sendable, Equatable {
    public var product: String
    public var version: String
    /// Generated once per installation and kept, including across sign-outs.
    public var clientIdentifier: String
    public var platform: String
    public var platformVersion: String
    public var device: String
    public var deviceName: String

    public init(product: String = "Streamarr", version: String, clientIdentifier: String, platform: String,
                platformVersion: String, device: String, deviceName: String) {
        self.product = product
        self.version = version
        self.clientIdentifier = clientIdentifier
        self.platform = platform
        self.platformVersion = platformVersion
        self.device = device
        self.deviceName = deviceName
    }
}

/// A member of the account's household (Plex Home): each has their own watch history, and managed
/// members may see only some libraries.
public struct HomeUser: Sendable, Equatable, Identifiable, Codable {
    /// The backend's ID for switching to this user.
    public let id: String
    /// The same user's `Account.id`, when the backend gives it (to recognise the signed-in user).
    public let accountID: String?
    public let name: String
    public let avatar: URL?
    /// The household's administrator (the account owner).
    public let isAdmin: Bool
    /// Switching to this user needs their PIN.
    public let isProtected: Bool
    /// A managed user (restricted content, no sign-in of their own).
    public let isRestricted: Bool

    public init(id: String, accountID: String? = nil, name: String, avatar: URL? = nil, isAdmin: Bool = false,
                isProtected: Bool = false, isRestricted: Bool = false) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.avatar = avatar
        self.isAdmin = isAdmin
        self.isProtected = isProtected
        self.isRestricted = isRestricted
    }
}
