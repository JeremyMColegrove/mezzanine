#if os(iOS) || os(tvOS)
import AVFoundation
#endif
import DesignSystem
import Foundation
import MediaCore
import os

/// Music's part in the system: Now Playing (Control Center, the lock screen, the Mac's menu bar and
/// media keys, the Apple TV remote app) with next/previous, shuffle and repeat, and pausing for
/// audio interruptions (resuming after one when the system says to). It holds no screen awake
/// itself (Now Playing does, through `MusicPlayer.keepScreenOn`). Given up while a video plays, and taken back after.
@MainActor
final class MusicSystem {
    private let center = NowPlayingCenter()
    private(set) var isActive = false
    private var artworkURL: URL?
    private var artworkTask: Task<Void, Never>?
    private var watchers: [Task<Void, Never>] = []
    private static let logger = Logger(subsystem: AppLog.subsystem, category: "AppCore.Music")

    struct Interruptions {
        let pause: () -> Void
        /// The interruption is over and the system suggests carrying on.
        let resume: () -> Void
    }

    func activate(_ commands: NowPlayingCenter.Commands, interruptions: Interruptions) {
        guard !isActive else { return }
        isActive = true
        center.activate(commands)
        #if os(iOS) || os(tvOS)
        watch(interruptions)
        #endif
        let url = artworkURL
        artworkURL = nil
        setArtwork(url)
    }

    func deactivate() {
        guard isActive else { return }
        isActive = false
        watchers.forEach { $0.cancel() }
        watchers = []
        artworkTask?.cancel()
        center.clear()
    }

    func update(_ snapshot: NowPlayingCenter.Snapshot) {
        guard isActive else { return }
        center.update(snapshot)
    }

    /// The album cover; loaded once per URL.
    func setArtwork(_ url: URL?) {
        if isActive, url == artworkURL { return }
        artworkURL = url
        guard isActive else { return }
        artworkTask?.cancel()
        center.setArtwork(nil)
        guard let url else { return }
        artworkTask = Task { [weak self] in
            let image = await ImagePipeline.shared.image(for: url, maxPixelSize: 900)
            guard !Task.isCancelled else { return }
            self?.center.setArtwork(image)
        }
    }

    #if os(iOS) || os(tvOS)
    private func watch(_ interruptions: Interruptions) {
        watchers.append(Task {
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
                let info = note.userInfo
                switch (info?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) {
                case .began:
                    Self.logger.info("Music paused: audio interrupted")
                    interruptions.pause()
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                    if options.contains(.shouldResume) { interruptions.resume() }
                default:
                    break
                }
            }
        })
        #if os(iOS)
        watchers.append(Task {
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard raw.flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable else { continue }
                Self.logger.info("Music paused: the audio output went away")
                interruptions.pause()
            }
        })
        #endif
    }
    #endif
}
