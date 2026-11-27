import os
import MediaCore

/// PlaybackKit hides the player engines (AVPlayer, libmpv) behind `PlayerAdapter` (Milestone 3).
public enum PlaybackKit {
    static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit")
}
