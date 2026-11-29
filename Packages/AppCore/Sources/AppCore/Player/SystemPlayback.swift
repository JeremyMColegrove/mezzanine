#if os(iOS) || os(tvOS)
import AVFoundation
#endif
import CoreGraphics
import DesignSystem
import Foundation
import MediaCore
import Observation
import os

/// The player's part in the system while it is open: Control Center's Now Playing and its commands
/// (`NowPlayingCenter`), the screen kept awake while it plays, and pausing for audio interruptions.
@MainActor
final class SystemPlayback {
    /// What the system shows, read twice a second; nil: nothing to show yet.
    struct State {
        /// Loading or playing: keep the screen awake.
        var active: Bool
        var nowPlaying: NowPlayingCenter.Snapshot?
    }

    private let nowPlaying = NowPlayingCenter()
    private var task: Task<Void, Never>?
    private var interruptionTasks: [Task<Void, Never>] = []
    private var artworkTask: Task<Void, Never>?
    /// When play/pause last toggled: one press can arrive both as the remote's command (Control
    /// Center's) and as the app's own press handler, and must toggle once.
    private var lastToggle = Date.distantPast
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore.Player")

    /// The app toggled play/pause itself (its own press handler).
    func noteToggle() { lastToggle = Date() }

    /// From now on Now Playing follows `state`, and its commands drive the player.
    /// - Parameter state: read every half second (also where the caller checks timers).
    func start(_ commands: NowPlayingCenter.Commands, state: @escaping @MainActor () -> State) {
        nowPlaying.activate(.init(
            play: commands.play,
            pause: commands.pause,
            toggle: { [weak self] in
                guard let self, Date().timeIntervalSince(self.lastToggle) > 0.4 else { return }
                commands.toggle()
            },
            seek: commands.seek,
            skip: commands.skip
        ))
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.publish(state())
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        #if os(iOS) || os(tvOS)
        watchAudioInterruptions(pause: commands.pause)
        #endif
    }

    private func publish(_ state: State) {
        ScreenAwake.hold(state.active)
        if let snapshot = state.nowPlaying { nowPlaying.update(snapshot) }
    }

    /// The poster (the episode's still for an episode) for Control Center.
    func loadArtwork(_ url: URL?) {
        artworkTask?.cancel()
        nowPlaying.setArtwork(nil)
        guard let url else { return }
        artworkTask = Task { [weak self] in
            let image = await ImagePipeline.shared.image(for: url, maxPixelSize: 900)
            guard !Task.isCancelled else { return }
            self?.nowPlaying.setArtwork(image)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        interruptionTasks.forEach { $0.cancel() }
        interruptionTasks = []
        artworkTask?.cancel()
        nowPlaying.clear()
        ScreenAwake.hold(false)
    }

    #if os(iOS) || os(tvOS)
    /// Another app's audio (a call, Siri), or on iPhone the output disappearing (headphones
    /// unplugged): pause rather than play on silently or out of the TV's speakers.
    private func watchAudioInterruptions(pause: @escaping () -> Void) {
        interruptionTasks = [Task {
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard raw.flatMap(AVAudioSession.InterruptionType.init) == .began else { continue }
                Self.logger.info("Paused: audio interrupted")
                pause()
            }
        }]
        #if os(iOS)
        // Not on Apple TV: the HDMI route is rebuilt when the TV switches mode (Dolby Vision,
        // frame rate) as a film starts, and that must not pause it.
        interruptionTasks.append(Task {
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard raw.flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable else { continue }
                Self.logger.info("Paused: the audio output went away")
                pause()
            }
        })
        #endif
    }
    #endif
}

/// A sleep timer's clock: when it ends, and when its last-minute warning is due. Wall-clock time
/// (pausing doesn't stop it).
@MainActor
@Observable
final class SleepTimerClock {
    private(set) var timer: PlayerModel.SleepTimer?
    /// When a timed sleep timer ends.
    private(set) var deadline: Date?
    /// A timed sleep timer is in its last minute.
    private(set) var warningDue = false
    @ObservationIgnored private var task: Task<Void, Never>?

    /// - Parameter fire: called when a timed timer ends (`endOfItem` is the player's to notice).
    func set(_ timer: PlayerModel.SleepTimer?, warningLead: TimeInterval, fire: @escaping @MainActor () -> Void) {
        cancel()
        self.timer = timer
        warningDue = false
        guard case let .minutes(minutes) = timer else { return deadline = nil }
        let length = TimeInterval(minutes * 60)
        let deadline = Date().addingTimeInterval(length)
        self.deadline = deadline
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, length - warningLead)))
            guard !Task.isCancelled else { return }
            self?.warningDue = true
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            fire()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
