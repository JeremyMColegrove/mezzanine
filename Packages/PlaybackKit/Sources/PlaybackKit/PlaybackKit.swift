import os
import PlexKit

/// PlaybackKit hides the player engines (AVPlayer, libmpv) behind `PlayerAdapter` (Milestone 3).
public enum PlaybackKit {
    static let logger = Logger(subsystem: PlexKit.subsystem, category: "PlaybackKit")
}
