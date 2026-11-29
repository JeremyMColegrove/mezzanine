import Foundation

/// Opens a stream in one engine after another until one can: the plan's engine, then the next
/// plan's when it can't open the file (or, for a server conversion, AVPlayer then MPV). Used by
/// every opening: starting, reopening for a track or quality, and a quality switch's standby stream.
@MainActor
struct EngineAttempts {
    struct Attempt {
        var engine: EngineChoice
        /// nil for a server conversion (its tracks are burned in).
        var plan: PlaybackPlan?
    }

    let makePlayer: @MainActor (EngineChoice) throws -> any PlayerAdapter

    /// - Parameters:
    ///   - source: what to load for an attempt.
    ///   - willLoad: each player just before it loads (the view shows its layer meanwhile).
    ///   - didFail: each player that didn't open (it is stopped after).
    ///   - next: the attempt after `attempt` failed with `error`; nil gives up, throwing
    ///     `SessionError.playback(error)`.
    /// - Returns: the loaded player and the attempt that opened it. Cancellation stops the player
    ///   and throws without trying another engine (the engine isn't to blame).
    func open(_ first: Attempt, startAt position: TimeInterval, source: (Attempt) -> PlayerSource,
              willLoad: (any PlayerAdapter, Attempt) -> Void = { _, _ in },
              didFail: (any PlayerAdapter) -> Void = { _ in },
              next: (Attempt, PlaybackError) throws -> Attempt?) async throws -> (any PlayerAdapter, Attempt) {
        var attempt = first
        while true {
            let player: any PlayerAdapter
            do {
                player = try makePlayer(attempt.engine)
            } catch let error as PlaybackError {
                attempt = try following(attempt, error, next)
                continue
            }
            willLoad(player, attempt)
            do {
                try await player.load(source(attempt), startAt: position)
            } catch let error as PlaybackError {
                didFail(player)
                player.stop()
                try Task.checkCancellation()
                attempt = try following(attempt, error, next)
                continue
            } catch {
                didFail(player)
                player.stop()
                throw error
            }
            if Task.isCancelled {
                didFail(player)
                player.stop()
                throw CancellationError()
            }
            return (player, attempt)
        }
    }

    private func following(_ attempt: Attempt, _ error: PlaybackError,
                           _ next: (Attempt, PlaybackError) throws -> Attempt?) throws -> Attempt {
        guard let following = try next(attempt, error) else { throw PlaybackSession.SessionError.playback(error) }
        return following
    }
}
