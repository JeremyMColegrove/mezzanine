import Foundation
import MediaCore
import Testing
@testable import PlexKit

@Suite struct PreviewThumbnailTests {
    static let images = (0..<5).map { Data("jpeg-\($0)".utf8) }

    @Test func parsesTimesAndPictures() throws {
        let thumbnails = try BIFParser.parse(BIFParser.make(images: Self.images, intervalMilliseconds: 2000))
        #expect(thumbnails.frames.map(\.time) == [0, 2, 4, 6, 8])
        #expect(thumbnails.imageData(at: 3) == Data("jpeg-3".utf8))
        #expect(thumbnails.imageData(at: 5) == nil)
    }

    @Test func zeroMultiplierMeansOneSecond() throws {
        let thumbnails = try BIFParser.parse(BIFParser.make(images: Self.images, intervalMilliseconds: 0))
        #expect(thumbnails.frames.last?.time == 4)
    }

    @Test(arguments: [(-1.0, 0), (0, 0), (3.9, 1), (4, 2), (100, 4)])
    func frameAtTime(time: TimeInterval, expected: Int) throws {
        let thumbnails = try BIFParser.parse(BIFParser.make(images: Self.images, intervalMilliseconds: 2000))
        #expect(thumbnails.frameIndex(at: time) == expected)
    }

    @Test func rejectsOtherDataAndTruncation() throws {
        #expect(throws: BIFParser.ParseError.notBIF) { try BIFParser.parse(Data("<html>".utf8)) }
        let bif = BIFParser.make(images: Self.images)
        #expect(throws: BIFParser.ParseError.badIndex) { try BIFParser.parse(bif.prefix(bif.count - 3)) }
        #expect(throws: BIFParser.ParseError.truncated) { try BIFParser.parse(bif.prefix(70)) }
    }

    @Test func request() {
        let request = PlexServerAPI.Endpoint.previewIndex(PlexServerAPI.stub(), partID: "4242")
        #expect(request.urlRequest(client: PlexFixtures.client).url?.absoluteString == "https://pms.test:32400/library/parts/4242/indexes/sd")
    }

    @Test(arguments: [("sd", true), ("sd,hd", true), ("", false), (nil, false)] as [(String?, Bool)])
    func indexesFlag(value: String?, expected: Bool) throws {
        var json: [String: Any] = ["id": 1, "key": "/library/parts/1/file.mkv"]
        json["indexes"] = value
        let dto = try JSONDecoder().decode(PartDTO.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(dto.part.hasPreviewThumbnails == expected)
    }

    @Test func noRequestWithoutThumbnails() async throws {
        let part = MediaPart(id: "1", key: "/library/parts/1/file.mkv")
        #expect(try await PlexServerAPI.stub().previewThumbnails(for: part) == nil)
    }
}

/// Live: if any recorded detail has preview thumbnails, they download and parse. Read-only.
@Suite(.tags(.integration), .enabled(if: LiveSession.current != nil && ProcessInfo.processInfo.environment["PLEX_PREVIEW_ITEM"] != nil,
                                     "Set PLEX_PREVIEW_ITEM to a ratingKey whose file has preview thumbnails"))
struct PreviewThumbnailIntegrationTests {
    @Test func downloadsAndParses() async throws {
        let api = try await PlexServerIntegrationTests().backend()
        let key = try #require(ProcessInfo.processInfo.environment["PLEX_PREVIEW_ITEM"])
        let detail = try await api.item(ItemID(serverID: api.serverID, key: key))
        let part = try #require(detail.item.media.first?.parts.first)
        #expect(part.hasPreviewThumbnails, "the server reports no preview thumbnails for \(key)")
        let thumbnails = try #require(try await api.previewThumbnails(for: part))
        #expect(thumbnails.frames.count > 10)
        let first = try #require(thumbnails.imageData(at: 0))
        #expect(first.starts(with: [0xFF, 0xD8]), "a JPEG")
    }
}
