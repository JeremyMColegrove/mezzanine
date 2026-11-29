import Foundation
import Testing
@testable import MediaCore

@Suite struct AppLinkTests {
    static let id = ItemID(serverID: "abc123", key: "4100")

    @Test func roundTrips() {
        for link in [AppLink.play(Self.id), .show(Self.id)] {
            #expect(AppLink(url: link.url) == link)
        }
        #expect(AppLink.play(Self.id).url.absoluteString == "streamarr://play?server=abc123&key=4100")
    }

    @Test func keysWithReservedCharactersSurvive() {
        let id = ItemID(serverID: "s&1", key: "a/b?c=d")
        #expect(AppLink(url: AppLink.show(id).url) == .show(id))
    }

    @Test func rejectsOtherURLs() {
        #expect(AppLink(url: URL(string: "https://example.com/play?server=a&key=b")!) == nil)
        #expect(AppLink(url: URL(string: "streamarr://delete?server=a&key=b")!) == nil)
        #expect(AppLink(url: URL(string: "streamarr://play?server=a")!) == nil)
        #expect(AppLink(url: URL(string: "streamarr://play?server=&key=b")!) == nil)
    }

    @Test func snapshotReadsWhatWasWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let snapshot = TopShelfSnapshot(sections: [.init(title: "Continue Watching", items: [
            .init(id: Self.id, title: "Johnny English", image: "x.jpg", progress: 0.4),
        ])])
        try JSONEncoder().encode(snapshot).write(to: folder.appendingPathComponent(TopShelfSnapshot.fileName))
        #expect(TopShelfSnapshot.read(from: folder) == snapshot)
        #expect(TopShelfSnapshot.folder(bundle: Bundle(for: BundleToken.self)) == nil, "no app group outside the TV app")
    }
}

private final class BundleToken {}
