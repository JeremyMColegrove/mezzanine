import Foundation
import MediaCore
import Testing
@testable import AppCore

@Suite struct TopShelfPublisherTests {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("TopShelf-\(UUID().uuidString)")
    }

    static func entry(_ key: String, resume: TimeInterval? = nil) -> TopShelfPublisher.Entry {
        var item = MediaItem(id: ItemID(serverID: "srv", key: key), type: .movie, title: "Movie \(key)")
        item.duration = 100
        item.resumePosition = resume
        return .init(item: item, title: item.title, imageURL: nil)
    }

    @Test func writesSectionsAndClears() async throws {
        let folder = Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let publisher = TopShelfPublisher(folder: folder)
        let many = (0..<15).map { Self.entry("\($0)") }
        await publisher.publish([
            .init(title: "Continue Watching", entries: [Self.entry("a", resume: 25)]),
            .init(title: "Up Next", entries: many),
            .init(title: "Empty", entries: []),
        ])
        let snapshot = try #require(TopShelfSnapshot.read(from: folder))
        #expect(snapshot.sections.map(\.title) == ["Continue Watching", "Up Next"], "empty sections are left out")
        #expect(snapshot.sections[0].items.first?.progress == 0.25)
        #expect(snapshot.sections[1].items.count == TopShelfPublisher.itemsPerSection)
        #expect(snapshot.sections[1].items.first?.progress == nil, "not started: no progress bar")

        await publisher.clear()
        #expect(TopShelfSnapshot.read(from: folder) == nil, "signed out: nothing of the account stays")
    }

    @Test func fileNamesAreSafe() {
        let name = TopShelfPublisher.fileName(for: ItemID(serverID: "a/b", key: "../x y"))
        #expect(!name.contains("/") && !name.contains(" ") && name.hasSuffix(".jpg"))
    }
}
