import Foundation
import Observation

/// Where settings live. Local for now (`UserDefaultsSettingsStore`); CloudKit sync comes in M10
/// behind the same protocol. Never holds secrets: tokens stay in the Keychain.
public protocol SettingsStore: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

public final class UserDefaultsSettingsStore: SettingsStore, @unchecked Sendable {
    // UserDefaults is thread-safe.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }

    public func set(_ data: Data?, forKey key: String) {
        if let data { defaults.set(data, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

public final class InMemorySettingsStore: SettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? { lock.withLock { values[key] } }
    public func set(_ data: Data?, forKey key: String) { lock.withLock { values[key] = data } }
}

extension SettingsStore {
    func value<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    func setValue<T: Encodable>(_ value: T?, forKey key: String) {
        set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}

/// The user's settings, observable by the UI.
@MainActor
@Observable
public final class AppSettings {
    private let store: SettingsStore

    public init(store: SettingsStore) {
        self.store = store
        allowInsecureConnections = store.value(Bool.self, forKey: Keys.allowInsecure) ?? false
    }

    /// Also try plain-HTTP server addresses. Off by default: over HTTP the server's credential crosses
    /// the network unencrypted. Takes effect the next time the app opens.
    public var allowInsecureConnections: Bool {
        didSet { store.setValue(allowInsecureConnections, forKey: Keys.allowInsecure) }
    }

    /// Servers seen last time, so the sidebar has names before the server list arrives (and offline).
    /// No credentials: just what the sidebar shows.
    var knownServers: [KnownServer] {
        get { store.value([KnownServer].self, forKey: Keys.knownServers) ?? [] }
        set { store.setValue(newValue, forKey: Keys.knownServers) }
    }

    func clearAccountData() {
        store.set(nil, forKey: Keys.knownServers)
    }

    private enum Keys {
        static let allowInsecure = "connections.allowInsecure"
        static let knownServers = "servers.known"
    }
}

struct KnownServer: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let owned: Bool
}
