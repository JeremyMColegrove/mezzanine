import Foundation
import MediaCore
import Testing
@testable import AppCore

/// The timeline's chapters: the server's, named from the file (`ChapterNames`).
@Suite struct ChapterNamesTests {
    private func chapter(_ index: Int, _ start: TimeInterval, _ title: String? = nil) -> Chapter {
        Chapter(index: index, title: title, start: start, end: start + 600, image: nil)
    }

    @Test func theFileNamesTheServersChapters() {
        let server = [chapter(1, 0), chapter(2, 721.221), chapter(3, 1401.65)]
        let file = [chapter(1, 0, "Opening"), chapter(2, 721.2, "The Heist"), chapter(3, 1401.6, "Escape")]
        let merged = ChapterNames.merged(server: server, file: file)
        #expect(merged.map(\.title) == ["Opening", "The Heist", "Escape"])
        #expect(merged.map(\.start) == server.map(\.start), "the server's times stay")
    }

    @Test func genericNamesAreNoNames() {
        for title in ["Chapter 1", "Chapter 01", "chapter 12", "Ch. 3", "Chapitre 4", "Kapitel 5", "7", "00:12:34.567", "12:34", "  "] {
            #expect(ChapterNames.name(title) == nil, "\(title)")
        }
        #expect(ChapterNames.name("Chapter One") == "Chapter One")
        #expect(ChapterNames.name("1984") == nil, "a bare number reads as a number")
        #expect(ChapterNames.name("Act 2: The Return") == "Act 2: The Return")
    }

    @Test func theServersOwnNameWins() {
        let merged = ChapterNames.merged(server: [chapter(1, 0, "Server name"), chapter(2, 100)],
                                         file: [chapter(1, 0, "File name"), chapter(2, 100, "Second")])
        #expect(merged.map(\.title) == ["Server name", "Second"])
    }

    @Test func withoutServerChaptersTheFilesAreUsed() {
        let merged = ChapterNames.merged(server: [], file: [chapter(1, 0, "A"), chapter(2, 50, "Chapter 2")])
        #expect(merged.map(\.title) == ["A", nil])
    }

    @Test func chaptersFarApartAreMatchedInOrderWhenTheCountsAgree() {
        let merged = ChapterNames.merged(server: [chapter(1, 0), chapter(2, 300)],
                                         file: [chapter(1, 0, "A"), chapter(2, 310, "B")])
        #expect(merged.map(\.title) == ["A", "B"])
    }

    @Test func noFileChaptersLeavesTheServersAlone() {
        let server = [chapter(1, 0), chapter(2, 300)]
        #expect(ChapterNames.merged(server: server, file: []) == server)
    }
}
