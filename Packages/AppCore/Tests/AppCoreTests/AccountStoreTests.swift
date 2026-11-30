import Foundation
import MediaCore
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

        try accounts.save(AccountSession(account: .sample, token: "t"))
        #expect(try accounts.load() == AccountSession(account: .sample, token: "t"))

        try accounts.clear()
        #expect(try accounts.load() == nil)
        #expect(try accounts.clientIdentifier() == identifier, "signing out must not change the device identity")
    }

    @Test func keepsTheIdentifierFromBeforeTheRename() throws {
        let store = InMemorySecureStore(["plex.clientIdentifier": "old-id", "plex.accountToken": "t", "plex.user": "{}"])
        let accounts = AccountStore(store: store)
        #expect(try accounts.clientIdentifier() == "old-id")
        #expect(try store.string(for: "plex.clientIdentifier") == nil)
        try accounts.clear()
        #expect(try store.string(for: "plex.accountToken") == nil, "sign-out removes the old-format session too")
    }

    /// Exercises the real Keychain with a throwaway service name.
    @Test func keychainRoundTrip() throws {
        let store = KeychainStore(service: "app.mezzanine.tests.\(UUID().uuidString)")
        defer { try? store.set(nil, for: "k") }
        #expect(try store.string(for: "k") == nil)
        try store.set("one", for: "k")
        try store.set("two", for: "k")
        #expect(try store.string(for: "k") == "two")
        try store.set(nil, for: "k")
        #expect(try store.string(for: "k") == nil)
    }
}
