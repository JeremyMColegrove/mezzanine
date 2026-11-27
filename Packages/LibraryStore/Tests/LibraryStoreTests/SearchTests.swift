import Foundation
import MediaCore
import Testing
@testable import LibraryStore

@Suite struct SearchTests {
    func store() async throws -> LibraryStore {
        try await LibraryStore.with([
            Make.movie("matrix", "The Matrix") { $0.sortTitle = "Matrix"; $0.summary = "A hacker learns the truth." },
            Make.movie("mad", "Mad Max: Fury Road") { $0.summary = "In a post-apocalyptic wasteland." },
            Make.movie("amelie", "Amélie") { $0.originalTitle = "Le Fabuleux Destin d'Amélie Poulain" },
            Make.movie("heat", "Heat") { $0.cast = [Person(name: "Al Pacino", role: "Vincent Hanna", image: nil)]; $0.directors = ["Michael Mann"] },
            Make.movie("summary", "Speed") { $0.summary = "A bus rigged to explode, unlike the matrix of traffic." },
            Make.movie("reloaded", "The Matrix Reloaded") { $0.sortTitle = "Matrix Reloaded" },
            Make.movie("animatrix", "The Animatrix"),
            Make.movie("go", "Go"),
            Make.movie("ran", "Ran") { $0.originalTitle = "乱" },
        ])
    }

    @Test func partialWordMatches() async throws {
        let results = try await store().search("atri")
        #expect(Set(results.map(\.id.key)) == ["matrix", "reloaded", "animatrix", "summary"])
    }

    /// Title matches always rank above summary matches.
    @Test func titleMatchesRankAboveSummaryMatches() async throws {
        let keys = try await store().search("matrix").map(\.id.key)
        #expect(keys.last == "summary")
        #expect(Set(keys.prefix(3)) == ["matrix", "reloaded", "animatrix"])
    }

    @Test func exactTitleThenPrefixThenContains() async throws {
        let store = try await store()
        #expect(try await store.search("the matrix").map(\.id.key).prefix(2) == ["matrix", "reloaded"])
        // "matrix" is a prefix of the sort titles "Matrix" and "Matrix Reloaded", not of "The Animatrix".
        #expect(try await store.search("matrix").map(\.id.key).prefix(3) == ["matrix", "reloaded", "animatrix"])
    }

    @Test func caseAndDiacriticsAreIgnored() async throws {
        let store = try await store()
        #expect(try await store.search("AMELIE").map(\.id.key) == ["amelie"])
        #expect(try await store.search("amélie").map(\.id.key) == ["amelie"])
    }

    @Test func originalTitleRanksAboveSummary() async throws {
        #expect(try await store().search("fabuleux").map(\.id.key) == ["amelie"])
    }

    @Test func peopleAndCharacterNames() async throws {
        let store = try await store()
        #expect(try await store.search("pacino").map(\.id.key) == ["heat"])
        #expect(try await store.search("hanna").map(\.id.key) == ["heat"])
        #expect(try await store.search("michael mann").map(\.id.key) == ["heat"])
    }

    @Test func everyWordMustMatchSomewhere() async throws {
        let store = try await store()
        #expect(try await store.search("matrix reloaded").map(\.id.key) == ["reloaded"])
        #expect(try await store.search("matrix pacino").isEmpty)
    }

    /// Trigrams need three characters; shorter queries match titles and names directly.
    @Test func shortQueries() async throws {
        let store = try await store()
        #expect(try await store.search("go").map(\.id.key).first == "go")
        #expect(try await store.search("乱").map(\.id.key) == ["ran"])
        #expect(try await store.search("max ma").map(\.id.key) == ["mad"])
    }

    @Test func operatorsAndQuotesAreLiteral() async throws {
        let store = try await store()
        #expect(try await store.search("mad max: fury").map(\.id.key) == ["mad"])
        #expect(try await store.search("\"heat").isEmpty)
        #expect(try await store.search("NOT OR AND").isEmpty)
        #expect(try await store.search("   ").count == 9, "blank text is no search")
    }

    @Test func searchCombinesWithFilters() async throws {
        var filter = LibraryFilter(text: "matrix")
        filter.years = 2001...2010
        let store = try await LibraryStore.with([
            Make.movie("1", "The Matrix", year: 1999),
            Make.movie("2", "The Matrix Reloaded", year: 2003),
        ])
        #expect(try await store.keys(filter) == ["2"])
        #expect(try await store.count(matching: filter) == 1)
    }
}
