import Foundation
import MediaCore
import PlaybackKit

/// Makes playback sessions: the device's environment for the planner plus the engines.
/// The live one uses the real engines; tests pass fake players.
public struct PlaybackFactory: Sendable {
    let environment: @MainActor @Sendable () -> PlaybackEnvironment
    let makePlayer: @MainActor @Sendable (EngineChoice) throws -> any PlayerAdapter

    init(environment: @escaping @MainActor @Sendable () -> PlaybackEnvironment,
         makePlayer: @escaping @MainActor @Sendable (EngineChoice) throws -> any PlayerAdapter) {
        self.environment = environment
        self.makePlayer = makePlayer
    }

    @MainActor
    func makeSession(_ backend: any MediaServerBackend) -> PlaybackSession {
        PlaybackSession(backend: backend, environment: environment(), makePlayer: makePlayer)
    }

    /// AVPlayer and MPV, each drawing into its own layer. The native engine stays off in the app
    /// until it has bitmap subtitles (owner, 2026-11-27): `.conservative` doesn't offer it.
    /// Debug builds keep mpv's verbose log for the player's diagnostics key.
    #if DEBUG
    static let mpvLogLevel = "v"
    #else
    static let mpvLogLevel = "warn"
    #endif

    public static let live = PlaybackFactory(
        environment: { PlaybackEnvironment.conservative(platform: .current) },
        makePlayer: { engine in
            switch engine {
            case .avPlayer: AVPlayerEngine()
            case .mpv: try MPVEngine(videoLayer: MPVEngine.makeVideoLayer(), logLevel: mpvLogLevel)
            case .native: NativeEngine()
            }
        }
    )
}
