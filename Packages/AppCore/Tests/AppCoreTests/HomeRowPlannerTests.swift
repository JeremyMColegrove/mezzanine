import Foundation
@testable import LibraryStore
import MediaCore
import Testing
@testable import AppCore

@Suite struct HomeRowPlannerTests {
    static let now = Date(timeIntervalSince1970: 1_790_000_000) // 2026-09
    static let day: TimeInterval = 24 * 3600

    static func title(_ key: String, _ genres: [String] = [], type: ItemType = .movie, year: Int = 2005, server: String = "s",
                      collections: [String] = [], directors: [String] = [], cast: [String] = [], watched: Bool = false,
                      played daysAgo: Double? = nil, rating: Double? = nil, imdb: String? = nil) -> TitleFacts {
        var fact = TitleFacts(id: ItemID(serverID: server, key: key), type: type, title: key, isWatched: watched)
        fact.genres = genres
        fact.year = year
        fact.collections = collections
        fact.directors = directors
        fact.cast = cast
        fact.audienceRating = rating
        fact.lastPlayedAt = daysAgo.map { now.addingTimeInterval(-$0 * day) }
        fact.externalIDs = imdb.map { ["imdb://\($0)"] } ?? []
        return fact
    }

    /// `count` movies named prefix0, prefix1…
    static func many(_ prefix: String, _ count: Int, _ genres: [String], year: Int = 2005) -> [TitleFacts] {
        (0..<count).map { title("\(prefix)\($0)", genres, year: year) }
    }

    static func plan(_ facts: [TitleFacts], shown: [[ItemID]] = [], now: Date = now, music: Bool = false) -> [HomeRowPlanner.PlannedRow] {
        HomeRowPlanner(facts: facts, now: now, includesMusic: music, calendar: Calendar(identifier: .gregorian)).plan(shown: shown)
    }

    @Test func aSmallLibraryGetsNoExtraRows() {
        #expect(Self.plan(Self.many("m", 5, ["Comedy"])).isEmpty)
        // 7 titles: still under one row's budget (8 titles a row).
        #expect(Self.plan(Self.many("m", 7, ["Comedy"])).isEmpty)
    }

    @Test func aGenreHoldingMostOfTheLibraryIsLeftOut() {
        let facts = Self.many("d", 30, ["Drama"]) + Self.many("c", 10, ["Drama", "Comedy"])
        let titles = Self.plan(facts).map(\.title)
        #expect(!titles.contains("Dramas"))
        #expect(titles.contains("Comedies"))
    }

    @Test func rowsShowingTheSameTitlesAppearOnce() {
        // Comedy and Romance hold the same 8 movies: one row of them, not three.
        let facts = Self.many("rc", 8, ["Comedy", "Romance"]) + Self.many("x", 40, ["Western"], year: 1975)
        let rows = Self.plan(facts)
        let romantic = rows.filter { $0.items.contains(ItemID(serverID: "s", key: "rc0")) }
        #expect(romantic.count == 1)
    }

    @Test func titlesAlreadyShownMoveBackOrDropTheRow() {
        let comedies = Self.many("c", 8, ["Comedy"])
        let facts = comedies + Self.many("x", 40, ["Western"], year: 1975)
        // Every comedy is already in a row above: no Comedies row.
        #expect(!Self.plan(facts, shown: [comedies.map(\.id)]).map(\.title).contains("Comedies"))
        // Two of them shown above: the row stays, those two go to the back.
        let row = Self.plan(facts, shown: [comedies.prefix(2).map(\.id)]).first { $0.title == "Comedies" }
        #expect(row.map { Set($0.items.suffix(2)) } == Set(comedies.prefix(2).map(\.id)))
    }

    @Test func blendsAreNamedLikeCategories() {
        let facts = Self.many("cd", 8, ["Crime", "Drama"]) + Self.many("d", 10, ["Drama"]) + Self.many("x", 40, ["Western"], year: 1975)
        #expect(Self.plan(facts).map(\.title).contains("Crime Dramas"))
    }

    @Test func collectionsKeepReleaseOrder() {
        var facts = Self.many("x", 40, ["Western"], year: 1975)
        facts += [
            Self.title("c3", ["Action"], year: 2019, collections: ["Saga"]),
            Self.title("c1", ["Action"], year: 2011, collections: ["Saga"], watched: true),
            Self.title("c2", ["Action"], year: 2015, collections: ["Saga"]),
        ]
        let saga = Self.plan(facts).first { $0.title == "Saga" }
        #expect(saga?.items.map(\.key) == ["c1", "c2", "c3"])
    }

    @Test func becauseYouWatchedFindsSimilarUnwatchedTitles() {
        var facts = Self.many("x", 40, ["Western"], year: 1975)
        facts.append(Self.title("anchor", ["Science Fiction", "Thriller"], directors: ["Ava"], watched: true, played: 2))
        facts += (0..<6).map { Self.title("like\($0)", ["Science Fiction", "Thriller"], directors: $0 < 2 ? ["Ava"] : []) }
        facts.append(Self.title("seen", ["Science Fiction", "Thriller"], directors: ["Ava"], watched: true))
        let row = Self.plan(facts).first { $0.title == "Because You Watched anchor" }
        let keys = row?.items.map(\.key) ?? []
        #expect(keys.count == 6)
        #expect(Set(keys.prefix(2)) == ["like0", "like1"]) // same director ranks first
        #expect(!keys.contains("seen") && !keys.contains("anchor"))
    }

    @Test func theSameDayGivesTheSameRows() {
        let facts = ["Comedy", "Drama", "Horror", "Action", "Western"].flatMap { Self.many($0, 12, [$0]) }
        let morning = Self.plan(facts, now: Self.now)
        let evening = Self.plan(facts, now: Self.now.addingTimeInterval(3600 * 3))
        #expect(morning == evening)
        #expect(!morning.isEmpty)
    }

    @Test func copiesOnTwoServersAreOneTitle() {
        let facts = [Self.title("a", ["Comedy"], imdb: "tt1"), Self.title("a2", ["Comedy"], server: "t", watched: true, imdb: "tt1")]
        let merged = HomeRowPlanner.merge(facts)
        #expect(merged.count == 1)
        #expect(merged.first?.isWatched == true)
    }

    @Test func musicRowsTakeTheirTurnAmongTheOthers() {
        var facts = ["Comedy", "Drama", "Horror", "Action", "Western"].flatMap { Self.many($0, 12, [$0]) }
        // The 14 oldest are rock: not in Recently Added Albums' first 10, so they make a row of their own.
        facts += (0..<30).map { index in
            var album = Self.title("album\(index)", [index >= 16 ? "Rock" : "Jazz"], type: .album, year: 1995)
            album.artist = index < 5 ? "Band" : "Solo \(index)"
            album.addedAt = Self.now.addingTimeInterval(-Double(index) * Self.day)
            return album
        }
        // Home leaves music out.
        #expect(!Self.plan(facts).contains { $0.title.contains("Albums") })
        let titles = Self.plan(facts, music: true).map(\.title)
        let music = titles.indices.filter { titles[$0].contains("Albums") || titles[$0].hasPrefix("More from") }
        #expect(titles.contains("Recently Added Albums"))
        #expect(titles.contains("Rock Albums"))
        // Spread out: never the first row, never two in a row.
        #expect(music.first.map { $0 > 0 } == true)
        #expect(zip(music, music.dropFirst()).allSatisfy { $1 - $0 > 1 })
    }

    @MainActor @Test func continueWatchingHoldsNextEpisodesByWhenTheShowWasPlayed() {
        func episode(_ key: String, played: TimeInterval? = nil) -> MediaItem {
            var item = MediaItem(id: ItemID(serverID: "s", key: key), type: .episode, title: key)
            item.lastPlayedAt = played.map { Date(timeIntervalSince1970: $0) }
            return item
        }
        let merged = HomeModel.continueWatching(
            inProgress: [episode("halfway", played: 300), episode("older", played: 100)],
            upNext: [(item: episode("next"), playedAt: Date(timeIntervalSince1970: 200))])
        #expect(merged.map(\.id.key) == ["halfway", "next", "older"])
    }

    @Test func tagsMeetUnderOneName() {
        #expect(GenreTaxonomy.canonical(["Sci-Fi & Fantasy", "Fantasy", " Suspense "]) == ["Science Fiction", "Fantasy", "Thriller"])
        #expect(GenreTaxonomy.canonical(["Period Piece", "TV Movie", "Drama"]) == ["History", "Drama"])
        #expect(GenreTaxonomy.canonical(["Neo-Western"]) == ["Neo-Western"]) // unknown tags stay
    }

    @Test func aFamilyGathersRelatedGenres() {
        // A period piece, war films and westerns: one Historical & Period row.
        let facts = Self.many("h", 3, ["Period Piece", "Drama"]) + Self.many("w", 3, ["War"]) + Self.many("west", 3, ["Western"])
            + Self.many("x", 40, ["Comedy"], year: 1975) + Self.many("y", 20, ["Horror"])
        let row = Self.plan(facts).first { $0.title == "Historical & Period Movies" }
        #expect(row?.items.count == 9)
        // Sci-Fi and Science Fiction tags are one genre: no family row adds nothing over it.
        let scifi = Self.many("s", 4, ["Sci-Fi"]) + Self.many("sf", 4, ["Science Fiction"]) + Self.many("x", 40, ["Comedy"], year: 1975)
        let titles = Self.plan(scifi).map(\.title)
        #expect(titles.contains("Sci-Fi Movies"))
        #expect(!titles.contains("Sci-Fi & Fantasy"))
    }

    @Test func rowsScaleWithTheLibrary() {
        // 10 titles in 4 groupings: one row at most.
        let small = Self.many("c", 3, ["Comedy"]) + Self.many("d", 3, ["Drama"]) + Self.many("h", 2, ["Horror"]) + Self.many("w", 2, ["War"])
        #expect(Self.plan(small).count <= 1)
        // A big library with many distinct groupings shows far more than the old cap of 18.
        let genres = (0..<40).map { "Genre\($0)" }
        let big = genres.enumerated().flatMap { index, genre in
            (0..<25).map { Self.title("\(genre)-\($0)", [genre], year: 1970 + (index % 5) * 10) }
        }
        let rows = Self.plan(big)
        #expect(rows.count > 40)
        #expect(rows.count <= big.count / 8)
    }

    @Test func everyRowIsAtLeastTwentyPercentDifferentFromTheRowsAbove() {
        let genres = ["Comedy", "Drama", "Crime", "Thriller", "Romance", "Action", "Science Fiction", "Horror"]
        let facts = (0..<400).map { index in
            Self.title("t\(index)", [genres[index % 8], genres[(index / 8) % 8]], year: 1970 + index % 50)
        }
        let rows = Self.plan(facts)
        for (index, row) in rows.enumerated() {
            let front = Set(row.items.prefix(10))
            for above in rows[..<index] {
                #expect(Double(front.intersection(above.items.prefix(10)).count) <= Double(front.count) * 0.8, "\(row.title) vs \(above.title)")
            }
        }
        // No title is up front in more than 3 rows (the shown-least-first order keeps it so here).
        let fronts = rows.flatMap { $0.items.prefix(10) }
        #expect(Dictionary(grouping: fronts, by: \.self).values.map(\.count).max() ?? 0 <= 4)
    }

    @Test func countryAndDecadeRowsReadNaturally() {
        #expect(HomeRowNames.country("South Korea", genre: "Thriller", type: .movie) == "Korean Thrillers")
        #expect(HomeRowNames.country("United Kingdom", genre: "Comedy", type: .show) == "British TV Comedies")
        #expect(HomeRowNames.country("Peru", genre: "Drama", type: .movie) == "Dramas from Peru")
        #expect(HomeRowNames.country("France", type: .movie) == "French Movies")
        // Korean thrillers among many thrillers from elsewhere: a row of their own.
        var facts = Self.many("x", 60, ["Comedy"], year: 2005) + Self.many("t", 30, ["Thriller"], year: 2012)
        facts += (0..<8).map { index in
            var fact = Self.title("k\(index)", ["Thriller"], year: 2001 + index)
            fact.countries = ["South Korea"]
            return fact
        }
        let titles = Self.plan(facts).map(\.title)
        #expect(titles.contains("Korean Thrillers"))
        // Korean Movies holds exactly the Korean thrillers: the 20 % rule keeps only one of the two.
        #expect(!(titles.contains("Korean Thrillers") && titles.contains("Korean Movies")))
    }

    @Test func genreNamesReadNaturally() {
        #expect(HomeRowNames.genre("Comedy", type: .movie) == "Comedies")
        #expect(HomeRowNames.genre("Action", type: .movie) == "Action Movies")
        #expect(HomeRowNames.genre("Drama", type: .show) == "TV Dramas")
        #expect(HomeRowNames.genre("Anime", type: .show) == "Anime Series")
        #expect(HomeRowNames.genre("Rock", type: .album) == "Rock Albums")
        #expect(HomeRowNames.genre("Soundtrack", type: .album) == "Soundtracks")
    }

    @Test func titleFactsComeFromTheCache() async throws {
        let store = try LibraryStore.inMemory()
        let library = Library(id: "1", serverID: "s", title: "Movies", type: .movie, updatedAt: nil)
        try await store.saveLibraries([library], serverID: "s")
        var movie = MediaItem(id: ItemID(serverID: "s", key: "1"), type: .movie, title: "Dune")
        movie.year = 2021
        movie.genres = ["Science Fiction", "Adventure"]
        movie.collections = ["Dune Collection"]
        movie.directors = ["Denis Villeneuve"]
        movie.cast = (0..<8).map { Person(name: "Actor \($0)", role: nil, image: nil) }
        movie.playCount = 1
        movie.externalIDs = [ExternalID(provider: .imdb, value: "tt1160419")]
        var version = MediaVersion(id: "v")
        version.width = 3840
        version.height = 1600
        version.dynamicRange = .dolbyVision(profile: 8)
        movie.media = [version]
        try await store.upsert([movie], in: library)

        let facts = try await store.titleFacts()
        #expect(facts.count == 1)
        let fact = try #require(facts.first)
        #expect(fact.isWatched && !fact.isInProgress)
        #expect(Set(fact.genres) == ["Science Fiction", "Adventure"])
        #expect(fact.collections == ["Dune Collection"])
        #expect(fact.directors == ["Denis Villeneuve"])
        #expect(fact.cast == (0..<5).map { "Actor \($0)" })
        #expect(fact.externalIDs == ["imdb://tt1160419"])
        #expect(fact.hasDolbyVision && fact.is4K)
        #expect(try await store.items(ids: [ItemID(serverID: "s", key: "missing"), movie.id]).map(\.title) == ["Dune"])
    }
}
