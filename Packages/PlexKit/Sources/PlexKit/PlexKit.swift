import Foundation
import os

/// PlexKit is the only module allowed to know about Plex: URLs, headers and JSON shapes.
/// The real client arrives in Milestone 1.
public enum PlexKit {
    /// Logger subsystem shared by every Streamarr module; each module uses its own category.
    public static let subsystem = "app.streamarr"

    static let logger = Logger(subsystem: subsystem, category: "PlexKit")
}
