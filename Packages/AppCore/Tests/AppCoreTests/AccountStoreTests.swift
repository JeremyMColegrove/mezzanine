import Foundation
import PlexKit
import Testing
@testable import AppCore

@Suite struct AccountStoreTests {
    @Test func clientIdentifierIsGeneratedOnceAndKept() throws {
        let accounts = AccountStore(store: InMemorySecureStore())
        let first = try accounts.clientIdentifier()
        #expect(UUID(uuidString: first) != nil)
        #expect(try accounts.clientIdentifier() == first)
    }

    @Test func saveLoadAndClear() throws {
        let accounts = AccountStore(store: InMemorySecureStore())
        let identifier = try accounts.clientIdentifier()
        #expect(try accounts.load() == nil)

        try accounts.save(AuthSession(token: "t", user: .sample))
        #expect(try accounts.load() == SavedAccount(token: "t", user: .sample))

        try accounts.clear()
        #expect(try accounts.load() == nil)
        #expect(try accounts.clientIdentifier() == identifier, "signing out must not change the device identity")
    }

    /// Exercises the real Keychain with a throwaway service name.
    @Test func keychainRoundTrip() throws {
        let store = KeychainStore(service: "app.streamarr.tests.\(UUID().uuidString)")
        defer { try? store.set(nil, for: "k") }
        #expect(try store.string(for: "k") == nil)
        try store.set("one", for: "k")
        try store.set("two", for: "k")
        #expect(try store.string(for: "k") == "two")
        try store.set(nil, for: "k")
        #expect(try store.string(for: "k") == nil)
    }
}
