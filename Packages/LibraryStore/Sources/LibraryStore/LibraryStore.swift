import os
import PlexKit

/// Local cache of the Plex library: GRDB schema, sync engine, FTS5 search and smart rows (Milestone 2).
public enum LibraryStore {
    static let logger = Logger(subsystem: PlexKit.subsystem, category: "LibraryStore")
}
