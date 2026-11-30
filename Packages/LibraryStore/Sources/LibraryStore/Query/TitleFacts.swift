import Foundation
import GRDB
import MediaCore

/// What Home's row planner needs to know about one movie, show or album, read without decoding the item's
/// JSON payload (a few small queries over the whole library, so planning stays cheap on Apple TV).
public struct TitleFacts: Sendable, Equatable {
    public let id: ItemID
    public let type: ItemType
    public var title: String
    public var year: Int?
    public var addedAt: Date?
    public var lastPlayedAt: Date?
    /// Movies: played at least once. Shows: every episode played.
    public var isWatched: Bool
    /// Movies: a resume position. Shows: some but not all episodes played.
    public var isInProgress: Bool
    public var criticRating: Double?
    public var audienceRating: Double?
    public var duration: TimeInterval?
    public var genres: [String] = []
    /// Collection titles (per server in the cache; the same title on two servers is one name here).
    public var collections: [String] = []
    public var directors: [String] = []
    /// The first few cast members, in billing order.
    public var cast: [String] = []
    /// Albums: the artist's name.
    public var artist: String?
    /// Production countries as the server names them ("United Kingdom").
    public var countries: [String] = []
    /// Movies: the studio. Shows: the network.
    public var studio: String?
    /// Catalogue IDs as "provider://value", for treating copies on two servers as one title.
    public var externalIDs: [String] = []
    /// Movies only: any version in Dolby Vision / in 4K.
    public var hasDolbyVision = false
    public var is4K = false

    public init(id: ItemID, type: ItemType, title: String, isWatched: Bool = false, isInProgress: Bool = false) {
        self.id = id
        self.type = type
        self.title = title
        self.isWatched = isWatched
        self.isInProgress = isInProgress
    }
}

extension LibraryStore {
    /// Facts for every movie, show and album in the cache.
    public func titleFacts(castLimit: Int = 5) async throws -> [TitleFacts] {
        try await writer.read { db in
            let decoder = JSONDecoder()
            var facts: [Int64: TitleFacts] = [:]
            var order: [Int64] = []
            let rows = try Row.fetchCursor(db, sql: """
                SELECT item.id, item.serverID, item.key, item.type, item.title, item.year, item.addedAt, item.lastPlayedAt,
                       item.criticRating, item.audienceRating, item.duration, item.playCount, item.resumePosition,
                       item.leafCount, item.viewedLeafCount, artist.title AS artist,
                       json_extract(CAST(item.payload AS TEXT), '$.studio') AS studio,
                       json_extract(CAST(item.payload AS TEXT), '$.countries') AS countries
                FROM item LEFT JOIN item artist ON item.type = 'album' AND artist.serverID = item.serverID
                    AND artist.key = item.parentKey AND artist.type = 'artist'
                WHERE item.type IN ('movie', 'show', 'album') ORDER BY item.id
                """)
            while let row = try rows.next() {
                let rowID: Int64 = row["id"]
                let type = ItemType(rawValue: row["type"] as String)
                let leaves: Int? = row["leafCount"], viewed = (row["viewedLeafCount"] as Int?) ?? 0
                let played = ((row["playCount"] as Int?) ?? 0) > 0
                let resume = ((row["resumePosition"] as Double?) ?? 0) > 0
                let watched = if let leaves { leaves > 0 && viewed >= leaves } else { played }
                let inProgress = if let leaves { viewed > 0 && viewed < leaves } else { resume && !played }
                var fact = TitleFacts(id: ItemID(serverID: row["serverID"], key: row["key"]), type: type, title: row["title"],
                                      isWatched: watched, isInProgress: inProgress)
                fact.year = row["year"]
                fact.addedAt = row["addedAt"]
                fact.lastPlayedAt = row["lastPlayedAt"]
                fact.criticRating = row["criticRating"]
                fact.audienceRating = row["audienceRating"]
                fact.duration = row["duration"]
                fact.artist = row["artist"]
                fact.studio = row["studio"]
                if let countries = (row["countries"] as String?)?.data(using: .utf8) {
                    fact.countries = (try? decoder.decode([String].self, from: countries)) ?? []
                }
                facts[rowID] = fact
                order.append(rowID)
            }
            let scope = "JOIN item ON item.id = t.itemID WHERE item.type IN ('movie', 'show', 'album')"
            for row in try Row.fetchAll(db, sql: "SELECT t.itemID, genre.name FROM itemGenre t JOIN genre ON genre.id = t.genreID \(scope)") {
                facts[row[0]]?.genres.append(row[1])
            }
            for row in try Row.fetchAll(db, sql: "SELECT t.itemID, collection.title FROM itemCollection t JOIN collection ON collection.id = t.collectionID \(scope)") {
                facts[row[0]]?.collections.append(row[1])
            }
            for row in try Row.fetchAll(db, sql: """
                SELECT t.itemID, t.kind, person.name FROM credit t JOIN person ON person.id = t.personID \(scope)
                AND (t.kind = 'director' OR (t.kind = 'actor' AND t.position < ?)) ORDER BY t.itemID, t.kind, t.position
                """, arguments: [castLimit]) {
                if (row[1] as String) == "director" { facts[row[0]]?.directors.append(row[2]) } else { facts[row[0]]?.cast.append(row[2]) }
            }
            for row in try Row.fetchAll(db, sql: "SELECT t.itemID, t.provider, t.value FROM externalID t \(scope)") {
                facts[row[0]]?.externalIDs.append("\(row[1] as String)://\(row[2] as String)")
            }
            for row in try Row.fetchAll(db, sql: """
                SELECT t.itemID, MAX(t.dynamicRange = 'dolbyVision'), MAX(t.resolution IN ('4k', '8k')) FROM mediaVersion t \(scope)
                GROUP BY t.itemID
                """) {
                facts[row[0]]?.hasDolbyVision = (row[1] as Bool?) ?? false
                facts[row[0]]?.is4K = (row[2] as Bool?) ?? false
            }
            return order.compactMap { facts[$0] }
        }
    }

    /// The cached items with these IDs, in the order given (IDs not in the cache are left out).
    public func items(ids: [ItemID]) async throws -> [MediaItem] {
        guard !ids.isEmpty else { return [] }
        return try await writer.read { db in
            var found: [ItemID: MediaItem] = [:]
            // SQLite allows 32,766 variables; 400 IDs (800 values) per statement stays far below.
            for chunk in stride(from: 0, to: ids.count, by: 400).map({ Array(ids[$0..<min($0 + 400, ids.count)]) }) {
                let condition = Array(repeating: "(serverID = ? AND key = ?)", count: chunk.count).joined(separator: " OR ")
                let arguments = StatementArguments(chunk.flatMap { [$0.serverID, $0.key] })
                for item in try Self.decodeItems(Row.fetchCursor(db, sql: "SELECT \(QueryBuilder.itemColumns) FROM item WHERE \(condition)",
                                                                  arguments: arguments)) {
                    found[item.id] = item
                }
            }
            return ids.compactMap { found[$0] }
        }
    }
}
