import Foundation
import PlexKit

/// What we remember about the signed-in account between launches.
public struct SavedAccount: Sendable, Equatable {
    public let token: String
    public let user: PlexUser
}

/// Persists the client identifier and the signed-in account in a `SecureStore`.
public struct AccountStore: Sendable {
    let store: any SecureStore

    enum Key {
        static let clientIdentifier = "plex.clientIdentifier"
        static let token = "plex.accountToken"
        static let user = "plex.user"
    }

    public init(store: any SecureStore) {
        self.store = store
    }

    /// Generated on first use and kept forever: Plex ties sign-in codes and devices to it.
    public func clientIdentifier() throws -> String {
        if let existing = try store.string(for: Key.clientIdentifier) { return existing }
        let identifier = UUID().uuidString
        try store.set(identifier, for: Key.clientIdentifier)
        return identifier
    }

    public func load() throws -> SavedAccount? {
        guard let token = try store.string(for: Key.token),
              let userJSON = try store.string(for: Key.user),
              let user = try? JSONDecoder().decode(PlexUser.self, from: Data(userJSON.utf8))
        else { return nil }
        return SavedAccount(token: token, user: user)
    }

    public func save(_ session: AuthSession) throws {
        try save(token: session.token, user: session.user)
    }

    func save(token: String, user: PlexUser) throws {
        let userJSON = String(decoding: try JSONEncoder().encode(user), as: UTF8.self)
        try store.set(token, for: Key.token)
        try store.set(userJSON, for: Key.user)
    }

    /// Signs out. Keeps the client identifier.
    public func clear() throws {
        try store.set(nil, for: Key.token)
        try store.set(nil, for: Key.user)
    }
}
