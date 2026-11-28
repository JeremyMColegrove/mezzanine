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

    /// The native engine first (on since it draws PGS/VobSub, native step 5), AVPlayer and MPV as
    /// fallbacks, each drawing into its own layer; the device as `CapabilityProbe` measures it.
    /// Debug builds keep mpv's verbose log for the player's diagnostics key.
    #if DEBUG
    static let mpvLogLevel = "v"
    #else
    static let mpvLogLevel = "warn"
    #endif

    public static let live = PlaybackFactory(
        environment: { CapabilityProbe.environment() },
        makePlayer: { engine in
            switch engine {
            case .avPlayer: AVPlayerEngine()
            case .mpv: try MPVEngine(videoLayer: MPVEngine.makeVideoLayer(), logLevel: mpvLogLevel)
            case .native: NativeEngine()
            }
        }
    )
}
