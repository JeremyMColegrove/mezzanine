import Foundation
import MediaCore
import GRDB
import Testing
@testable import LibraryStore

/// Search at the scale of a big library: 7,000 movies and 3,000 shows with 3 seasons of 10 episodes
/// each (100,000 searchable rows, episodes included, as on a real server), with English-like
/// summaries so common trigrams ("the", "and") match almost every row, as they do in real text.
///
/// Times what the search screen reads for each search (`BrowseModel.reload`): the count, the
/// first page of 120 and the scope's genres. Opt-in (building the library takes a while):
///
///     SEARCH_SCALE=1 swift test --package-path Packages/LibraryStore --filter SearchScaleTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SEARCH_SCALE"] != nil))
struct SearchScaleTests {
    static let common = ["the", "and", "of", "a", "to", "his", "her", "in", "their", "with", "an", "is", "who", "for"]
    static let names = ["Ava Stone", "Liam Hart", "Noah Reyes", "Mia Chen", "Ezra Cole", "Zoë Laurent", "Ivan Petrov",
                        "Sofia Marín", "Kenji Sato", "Amara Obi", "Lucas Berg", "Nina Rossi", "Christopher Nolan",
                        "Tom Hanks", "Meryl Streep", "Denis Villeneuve", "Greta Gerwig", "Cate Blanchett"]

    static func library() -> [MediaItem] {
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        // A big vocabulary of made-up words, with the benchmark's real words mixed in rarely, so a
        // word like "shadow" is in about 1% of titles, as real words are.
        let syllables = ["ka", "lo", "mi", "ren", "tor", "vas", "el", "quin", "dra", "sel", "mor", "ith", "an", "bel",
                         "cor", "dun", "fel", "gar", "hal", "jor", "lun", "nar", "pel", "ros", "sum", "tal", "ver", "wyn"]
        let vocabulary = (0..<4_000).map { _ in (0..<(2 + next(2))).map { _ in syllables[next(syllables.count)] }.joined() }
        let named = BenchmarkTests.words
        func word() -> String { next(20) == 0 ? named[next(named.count)] : vocabulary[next(vocabulary.count)] }
        func title() -> String { (0..<(1 + next(4))).map { _ in word().capitalized }.joined(separator: " ") }
        func summary(_ length: Int) -> String {
            (0..<length).map { _ in next(3) == 0 ? word() : common[next(common.count)] }.joined(separator: " ")
        }
        func cast(_ count: Int) -> [Person] {
            (0..<count).map { _ in Person(name: names[next(names.count)], role: vocabulary[next(vocabulary.count)].capitalized, image: nil) }
        }
        var items: [MediaItem] = []
        for index in 0..<7_000 {
            items.append(Make.movie("m\(index)", title(), year: 1930 + next(96), updated: Double(next(100_000))) { item in
                item.summary = summary(45)
                item.genres = [BenchmarkTests.genres[next(8)], BenchmarkTests.genres[next(8)]]
                item.cast = cast(10)
                item.directors = [names[next(names.count)]]
                item.writers = [names[next(names.count)]]
            })
        }
        for show in 0..<3_000 {
            var item = Make.show("s\(show)", title(), leaves: 30)
            item.summary = summary(45)
            item.genres = [BenchmarkTests.genres[next(8)]]
            item.cast = cast(10)
            items.append(item)
            for season in 1...3 {
                items.append(Make.season("s\(show)-\(season)", show: "s\(show)", index: season))
                for episode in 1...10 {
                    var item = Make.episode("s\(show)-\(season)-\(episode)", title(), show: "s\(show)",
                                            season: "s\(show)-\(season)", index: episode)
                    item.summary = summary(30)
                    items.append(item)
                }
            }
        }
        return items
    }

    static func ms(_ duration: Duration) -> String {
        String(format: "%6.1f", Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15)
    }

    /// The slowest of three runs (after a warm-up).
    static func slowest(_ body: () async throws -> Void) async throws -> Duration {
        try await body()
        let clock = ContinuousClock()
        var worst = Duration.zero
        for _ in 0..<3 { worst = max(worst, try await clock.measure { try await body() }) }
        return worst
    }

    @Test func searchAtTenThousandTitles() async throws {
        let clock = ContinuousClock()
        var store: LibraryStore!
        let build = try await clock.measure {
            // On disk, as in the app (a DatabasePool in WAL mode).
            let url = FileManager.default.temporaryDirectory.appending(path: "search-scale-\(UUID().uuidString)/cache.sqlite")
            store = try LibraryStore.open(at: url)
            try await store.fill(with: Self.library(), libraries: [.movies(), .shows()])
        }
        print("SCALE build: \(build)")
        var all = LibraryFilter()
        all.types = [.movie, .show, .artist, .album, .track]
        var movies = LibraryFilter()
        movies.types = [.movie]
        let queries = ["t", "sh", "the", "sha", "shadow", "star", "nolan", "christopher nolan",
                       "midnight garden", "the night", "zzz", "a storm"]
        var worstAll = Duration.zero, worstMovies = Duration.zero
        for query in queries {
            var search = all
            search.text = query
            var movieSearch = movies
            movieSearch.text = query
            var total = 0
            // The All scope: the best 30 of each kind, counted in the same pass.
            let perType = try await Self.slowest { total = try await store.pagePerType(matching: search, limit: 30).total }
            // One kind (Movies): the first page of 120, counted in the same pass.
            let page = try await Self.slowest { _ = try await store.page(matching: movieSearch, limit: 120) }
            if query.count >= 3 { worstAll = max(worstAll, perType); worstMovies = max(worstMovies, page) }
            print("SCALE \(query.padding(toLength: 18, withPad: " ", startingAt: 0)) matches \(String(total).padding(toLength: 6, withPad: " ", startingAt: 0)) All \(Self.ms(perType)) ms   Movies \(Self.ms(page)) ms")
        }
        print("SCALE slowest, 3+ characters: All \(Self.ms(worstAll)) ms, Movies \(Self.ms(worstMovies)) ms")
    }
}

extension LibraryStore {
    /// Saves items straight into this store's libraries (no sync), as `with` does for a fresh one.
    func fill(with items: [MediaItem], libraries: [Library]) async throws {
        for (serverID, libraries) in Dictionary(grouping: libraries, by: \.serverID) {
            try await saveLibraries(libraries, serverID: serverID)
        }
        for library in libraries {
            let mine = items.filter { item in
                item.id.serverID == library.serverID && LibrarySync.itemTypes(for: library.type).contains(item.type)
            }
            try await upsert(mine, in: library)
        }
    }
}
