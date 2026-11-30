import CoreGraphics
import Foundation
import MediaCore
import MediaPlayer
import os

/// The system's "Now Playing" for the player: the title, artwork and position in Control Center
/// (Apple TV, iPhone, the Mac's menu bar), and its commands back to the player. On Apple TV this is
/// also what the Remote in Control Center and the iPhone remote drive; on the Mac, the media keys.
///
/// The position is published with the playback rate, so the system advances it by itself; it is
/// re-sent only when the state changes or it drifts (a seek, a stall).
@MainActor
final class NowPlayingCenter {
    struct Commands {
        let play: () -> Void
        let pause: () -> Void
        let toggle: () -> Void
        let seek: (TimeInterval) -> Void
        let skip: (TimeInterval) -> Void
    }

    struct Snapshot: Equatable {
        var title: String
        var subtitle: String?
        var duration: TimeInterval
        var position: TimeInterval
        var playing: Bool
    }

    static let skipInterval: TimeInterval = 10
    private var published: Snapshot?
    private var publishedAt = Date.distantPast
    private var artwork: MPMediaItemArtwork?
    private var targets: [(MPRemoteCommand, Any)] = []
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "AppCore.NowPlaying")

    func activate(_ commands: Commands) {
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            targets.append((command, command.addTarget(handler: action)))
        }
        on(center.playCommand) { _ in commands.play(); return .success }
        on(center.pauseCommand) { _ in commands.pause(); return .success }
        on(center.togglePlayPauseCommand) { _ in commands.toggle(); return .success }
        on(center.changePlaybackPositionCommand) { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            commands.seek(event.positionTime)
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        on(center.skipForwardCommand) { _ in commands.skip(Self.skipInterval); return .success }
        on(center.skipBackwardCommand) { _ in commands.skip(-Self.skipInterval); return .success }
    }

    /// Sends `snapshot` if it differs from what the system shows (its own extrapolation included).
    func update(_ snapshot: Snapshot) {
        if let published, published.title == snapshot.title, published.subtitle == snapshot.subtitle,
           published.playing == snapshot.playing, abs(published.duration - snapshot.duration) < 1 {
            let expected = published.position + (published.playing ? Date().timeIntervalSince(publishedAt) : 0)
            if abs(expected - snapshot.position) < 1.5 { return }
        }
        published = snapshot
        publishedAt = Date()
        publish()
    }

    func setArtwork(_ image: CGImage?) {
        artwork = image.map(Self.makeArtwork)
        publish()
    }

    /// Nonisolated on purpose: MediaPlayer calls the request handler on its own queue
    /// (`MPNowPlayingInfoCenter/accessQueue`), so a closure formed in this `@MainActor` class would
    /// inherit main-actor isolation and trap the runtime isolation check.
    private nonisolated static func makeArtwork(_ image: CGImage) -> MPMediaItemArtwork {
        let size = CGSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in PlatformImage.make(image) }
    }

    func clear() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        published = nil
        artwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        #endif
    }

    private func publish() {
        guard let published else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: published.title,
            MPMediaItemPropertyPlaybackDuration: published.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: published.position,
            MPNowPlayingInfoPropertyPlaybackRate: published.playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if let subtitle = published.subtitle { info[MPMediaItemPropertyArtist] = subtitle }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        // Only the Mac reads `playbackState`; Apple TV and iPhone take it from the playback rate
        // above, and log "Ignoring setPlaybackState … entitlement" for every set (an entitlement
        // reserved for Apple's own apps).
        #if os(macOS)
        center.playbackState = published.playing ? .playing : .paused
        #endif
    }
}
