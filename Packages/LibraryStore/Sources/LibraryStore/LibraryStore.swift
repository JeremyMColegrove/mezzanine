import os
import MediaCore

/// Local cache of every server's library: GRDB schema, sync engine, FTS5 search and smart rows (Milestone 2).
public enum LibraryStore {
    static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "LibraryStore")
}
