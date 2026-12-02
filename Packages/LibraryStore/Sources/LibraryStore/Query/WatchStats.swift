import Foundation
import GRDB

/// The profile page's numbers: how much has been watched, across every server.
public struct WatchStats: Sendable, Equatable {
    /// Time spent watching movies and episodes: each one's length for every play, plus how far into
    /// it a play in progress has got.
    public var watchTime: TimeInterval
    /// Movies played at least once.
    public var movies: Int
    /// Shows with at least one episode played or started.
    public var shows: Int

    public init(watchTime: TimeInterval = 0, movies: Int = 0, shows: Int = 0) {
        self.watchTime = watchTime
        self.movies = movies
        self.shows = shows
    }
}

extension LibraryStore {
    /// Watch time, movies watched and shows started. A title on two servers counts once (matched by
    /// title and year; episodes by their show and position), with the larger of its two histories.
    public func watchStats() async throws -> WatchStats {
        try await writer.read { db in
            let row = try Row.fetchOne(db, sql: """
                WITH watched AS (
                    SELECT 'movie' AS kind, item.sortKey || '|' || coalesce(item.year, '') AS title, '' AS episode,
                           coalesce(item.playCount, 0) > 0 AS played,
                           coalesce(item.duration, 0) * coalesce(item.playCount, 0) + coalesce(item.resumePosition, 0) AS seconds
                    FROM item
                    WHERE item.type = 'movie' AND (coalesce(item.playCount, 0) > 0 OR coalesce(item.resumePosition, 0) > 0)
                    UNION ALL
                    SELECT 'episode', show.sortKey || '|' || coalesce(show.year, ''),
                           coalesce(e.parentIndex || 'x' || e.itemIndex, e.serverID || '/' || e.key),
                           coalesce(e.playCount, 0) > 0,
                           coalesce(e.duration, 0) * coalesce(e.playCount, 0) + coalesce(e.resumePosition, 0)
                    FROM item e JOIN item show ON show.serverID = e.serverID AND show.key = e.grandparentKey AND show.type = 'show'
                    WHERE e.type = 'episode' AND (coalesce(e.playCount, 0) > 0 OR coalesce(e.resumePosition, 0) > 0)
                ), titles AS (
                    SELECT kind, title, MAX(played) AS played, MAX(seconds) AS seconds
                    FROM watched GROUP BY kind, title, episode
                )
                SELECT total(seconds) AS watchTime,
                       (SELECT COUNT(*) FROM titles WHERE kind = 'movie' AND played) AS movies,
                       (SELECT COUNT(DISTINCT title) FROM titles WHERE kind = 'episode') AS shows
                FROM titles
                """)
            guard let row else { return WatchStats() }
            return WatchStats(watchTime: row["watchTime"] ?? 0, movies: row["movies"] ?? 0, shows: row["shows"] ?? 0)
        }
    }
}
