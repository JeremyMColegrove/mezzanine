import Foundation
import MediaCore

/// The chapters the player shows: the server's (its times and pictures) with the names the file
/// itself gives them. Plex lists a file's chapters without their names (verified: `Chapter` has no
/// `tag` on the test server's files, `chapterSource` "media"); the engine reads the names from the
/// container. Generic names ("Chapter 3", "Chapter 03", a timestamp) are no name at all: the
/// scrubber says "Chapter 3" for those itself, and the times row shows nothing.
enum ChapterNames {
    /// How far apart the server's and the file's start of one chapter may be.
    static let tolerance: TimeInterval = 1.5

    static func merged(server: [Chapter], file: [Chapter]) -> [Chapter] {
        let file = file.map { chapter in
            Chapter(index: chapter.index, title: name(chapter.title), start: chapter.start, end: chapter.end, image: chapter.image)
        }
        guard !server.isEmpty else { return file.count > 1 ? file : [] }
        let sameCount = file.count == server.count
        return server.enumerated().map { offset, chapter in
            let own = name(chapter.title)
            let match = file.min { abs($0.start - chapter.start) < abs($1.start - chapter.start) }
                .flatMap { abs($0.start - chapter.start) <= tolerance ? $0 : nil }
                ?? (sameCount ? file[offset] : nil)
            return Chapter(index: chapter.index, title: own ?? match?.title, start: chapter.start, end: chapter.end, image: chapter.image)
        }
    }

    /// `title` when it names the chapter; nil for empty and generic names.
    static func name(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        if title.wholeMatch(of: generic) != nil || title.wholeMatch(of: timestamp) != nil { return nil }
        return title
    }

    /// "Chapter 1", "Chapter 01", "Ch. 2", "Chapitre 3", "Kapitel 4", "Capítulo 5", or just "6".
    nonisolated(unsafe) private static let generic = #/(?i)((chapter|chapitre|kapitel|cap[ií]tulo|capitolo|hoofdstuk|ch\.?)\s*)?\#?\d+/#
    /// "00:12:34.567", "12:34", as some muxers name chapters.
    nonisolated(unsafe) private static let timestamp = #/\d{1,2}:\d{2}(:\d{2})?([.,]\d+)?/#
}
