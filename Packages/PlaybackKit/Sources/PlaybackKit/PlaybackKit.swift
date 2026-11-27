import os
import MediaCore
// The planner's vocabulary (EngineChoice, PlaybackPlan, PlaybackEnvironment…) is part of
// PlaybackKit's API: `PlayerAdapter.engine` is an `EngineChoice`, and sessions take environments.
@_exported import PlaybackPlanner

/// PlaybackKit hides the player engines (AVPlayer, libmpv) behind `PlayerAdapter` (Milestone 3).
/// What plays how is decided by `PlaybackPlanner`; engines carry out its plans.
public enum PlaybackKit {
    static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit")
}

public extension Platform {
    /// The platform this build runs on.
    static var current: Platform {
        #if os(tvOS)
        .tvOS
        #elseif os(iOS)
        .iOS
        #else
        .macOS
        #endif
    }
}

public extension SubtitlePolicy {
    /// Whether `engine` offers this sidecar file as a subtitle track.
    static func isOffered(_ sidecar: SidecarSubtitle, on engine: EngineChoice) -> Bool {
        isOffered(sidecarFormat: sidecar.format, on: engine)
    }
}

extension PlaybackError {
    /// Whether another engine might open the file. A network failure would fail there too.
    var allowsEngineFallback: Bool {
        switch self {
        case .cannotOpen, .unsupported, .engine: true
        case .network: false
        }
    }
}
