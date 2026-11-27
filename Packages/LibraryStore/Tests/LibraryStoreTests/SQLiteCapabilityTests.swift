import GRDB
import Testing

/// Milestone 2 depends on FTS5 with the trigram tokenizer (SQLite 3.34+). Check it is available
/// through GRDB with the platform's system SQLite before building on it.
@Suite struct SQLiteCapabilityTests {
    @Test func trigramTokenizerMatchesPartialWords() throws {
        let db = try DatabaseQueue()
        let matches = try db.write { db -> [String] in
            try db.execute(sql: "CREATE VIRTUAL TABLE t USING fts5(title, tokenize = 'trigram')")
            for title in ["The Matrix", "Mad Max: Fury Road", "Amélie"] {
                try db.execute(sql: "INSERT INTO t(title) VALUES (?)", arguments: [title])
            }
            return try String.fetchAll(db, sql: "SELECT title FROM t WHERE t MATCH ? ORDER BY rank", arguments: ["atri"])
        }
        #expect(matches == ["The Matrix"])
    }
}
