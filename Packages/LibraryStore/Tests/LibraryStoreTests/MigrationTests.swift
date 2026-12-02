import Foundation
import GRDB
import MediaCore
import Testing
@testable import LibraryStore

@Suite struct MigrationTests {
    static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryStoreTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("library.sqlite")
    }

    @Test func freshDatabaseHasTheWholeSchema() async throws {
        let store = try LibraryStore.inMemory()
        let tables = try await store.writer.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type IN ('table', 'trigger') ORDER BY name")
        }
        for table in ["server", "library", "syncState", "item", "genre", "itemGenre", "person", "credit",
                      "collection", "itemCollection", "mediaVersion", "externalID", "itemSearch", "item_deleted", "playlist", "playlistEntry"] {
            #expect(tables.contains(table), "missing \(table)")
        }
        let applied = try await store.writer.read { try Schema.migrator.appliedMigrations($0) }
        #expect(applied == ["v1", "v2-search-titles", "v3-playlists", "v4-playlist-entries-saved"])
    }

    @Test func reopeningKeepsTheCache() async throws {
        let url = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let store = try LibraryStore.open(at: url)
            try await store.saveLibraries([.movies()], serverID: serverA)
            try await store.upsert([Make.movie("1", "Heat")], in: .movies())
        }
        let reopened = try LibraryStore.open(at: url)
        #expect(try await reopened.keys(LibraryFilter()) == ["1"])
    }

    /// A cache written by a newer app version is rebuilt rather than misread.
    @Test func newerSchemaIsRebuilt() async throws {
        let url = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let store = try LibraryStore.open(at: url)
            try await store.saveLibraries([.movies()], serverID: serverA)
            try await store.upsert([Make.movie("1", "Heat")], in: .movies())
            try await store.writer.write { db in
                try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-from-the-future')")
            }
        }
        let reopened = try LibraryStore.open(at: url)
        #expect(try await reopened.keys(LibraryFilter()).isEmpty)
    }

    @Test func damagedFileIsRebuilt() async throws {
        let url = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 8_192).write(to: url)
        let store = try LibraryStore.open(at: url)
        try await store.saveLibraries([.movies()], serverID: serverA)
        #expect(try await store.libraries().count == 1)
    }

    /// tvOS can purge Caches at any time: a missing file is simply a new, empty cache.
    @Test func missingFileIsANewCache() async throws {
        let url = Self.temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        _ = try LibraryStore.open(at: url)
        try FileManager.default.removeItem(at: url.deletingLastPathComponent())
        let store = try LibraryStore.open(at: url)
        #expect(try await store.libraries().isEmpty)
    }

    @Test func eraseEmptiesEverything() async throws {
        let store = try await LibraryStore.with([Make.movie("1", "Heat") { $0.genres = ["Crime"] }])
        try await store.erase()
        #expect(try await store.libraries().isEmpty)
        #expect(try await store.search("heat").isEmpty)
        let rows = try await store.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM genre") }
        #expect(rows == 0)
    }

    /// Deleting an item removes its search row, tags and versions (trigger and cascades).
    @Test func deletingAnItemCleansUp() async throws {
        let store = try await LibraryStore.with([Make.movie("1", "Heat") { $0.genres = ["Crime"]; $0.directors = ["Michael Mann"] }])
        #expect(try await store.deleteItems(in: .movies(), type: .movie, keeping: []) == 1)
        let counts = try await store.writer.read { db in
            try ["itemSearch", "itemGenre", "credit", "mediaVersion"].map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(counts == [0, 0, 0, 0])
    }
}
