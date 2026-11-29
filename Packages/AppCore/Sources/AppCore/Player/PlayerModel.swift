#if os(iOS) || os(tvOS)
import AVFoundation
#endif
import DesignSystem
import Foundation
import ImageIO
import MediaCore
import Observation
import os
import PlaybackKit
import QuartzCore

/// The player screen's state: one `PlaybackSession` plus what the controls show (time, tracks,
/// skip and next-up prompts, the stats overlay). The app's view hosts `videoLayer` and draws
/// `subtitleText` over it.
@MainActor
@Observable
public final class PlayerModel: Identifiable {
    public enum Phase: Equatable {
        case loading
        case ready
        case failed(AlertContent)
    }

    /// An audio or subtitle choice in a picker.
    public struct TrackOption: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let isSelected: Bool
    }

    public struct StatsLine: Identifiable, Equatable, Sendable {
        public var id: String { label }
        public let label: String
        public let value: String
    }

    public let id = UUID()
    public private(set) var request: PlayRequest
    public private(set) var phase: Phase = .loading
    public private(set) var item: MediaItem?
    public private(set) var chapters: [Chapter] = []
    /// Shown while the player controls are visible: the stats overlay.
    public var showsStats = false

    private(set) var session: PlaybackSession?
    /// The server's scrubber pictures for the current file, once downloaded.
    private var thumbnails: PreviewThumbnails?
    @ObservationIgnored private var thumbnailCache: [Int: CGImage] = [:]
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var speedTask: Task<Void, Never>?
    /// Control Center's Now Playing and its commands; the screen kept awake while playing.
    @ObservationIgnored private let nowPlaying = NowPlayingCenter()
    @ObservationIgnored private var systemTask: Task<Void, Never>?
    @ObservationIgnored private var interruptionTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    /// When play/pause last toggled: one press can arrive both as the remote's command (Control
    /// Center's) and as the app's own press handler, and must toggle once.
    @ObservationIgnored private var lastToggle = Date.distantPast
    private unowned let library: LibraryModel
    private var backend: (any MediaServerBackend)?
    private var closed = false
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore.Player")

    init(request: PlayRequest, library: LibraryModel) {
        self.request = request
        self.library = library
    }

    // MARK: What the controls show

    /// "Movie title", or the show's name for an episode.
    public var title: String {
        guard let item else { return "" }
        return item.type == .episode ? (item.grandparentTitle ?? item.title) : item.title
    }

    /// "S1 · E3 · Episode title" for episodes; the year for movies.
    public var subtitle: String? {
        guard let item else { return nil }
        if item.type == .episode { return ItemText.episodeLabel(item, includeTitle: true) }
        return item.year.map(String.init)
    }

    public var isPlaying: Bool { session?.state == .playing }
    public var isBuffering: Bool { session?.state == .buffering || session?.state == .loading || phase == .loading }
    public var hasEnded: Bool { session?.state == .ended }
    public var currentTime: TimeInterval { pendingStart ?? session?.currentTime ?? 0 }
    /// Where playing will start, from when the item is known until the session takes over (the
    /// connection check runs first): shown on the timeline, and moved by a seek meanwhile.
    private var pendingStart: TimeInterval?

    /// Cover the video with black: during the first load, after a seek, until it gets there (the
    /// frame it opened on would flash by first).
    public var hidesPicture: Bool { session?.hidesPicture ?? false }
    public var duration: TimeInterval { session?.duration ?? item?.duration ?? 0 }

    /// The file is opening (not a stall or a resume): show the spinner at once.
    public var isOpening: Bool { phase == .loading || session?.state == .loading }
    /// Show the spinner only once buffering has lasted this long: engines report a moment of it on
    /// every resume (AVPlayer checks its buffer before playing), which isn't worth a flash.
    public static let spinnerDelay: Duration = .milliseconds(500)

    /// The layer to show: the current engine's (it changes when the session falls back to another engine).
    /// The engine still opening the file counts: its layer goes into the window before frames arrive.
    public var videoLayer: CALayer? { (session?.player ?? session?.loadingPlayer)?.videoLayer }

    /// The picture's width ÷ height once the file is open: the Mac window locks to it.
    public var videoAspectRatio: Double? { phase == .ready ? session?.videoAspectRatio : nil }

    #if os(tvOS)
    /// The TV mode this video wants (dynamic range such as Dolby Vision, and frame rate), for the
    /// window's `avDisplayManager`; nil when nothing is playing or the display should be left alone.
    public var displayCriteria: AVDisplayCriteria? { phase == .ready ? session?.player?.displayCriteria : nil }
    #endif

    /// Text to draw over the video, for engines that leave subtitles to the app.
    public var subtitleText: AttributedString? {
        guard let player = session?.player, !player.drawsSubtitles,
              let text = session?.subtitle?.attributed, !text.characters.isEmpty else { return nil }
        return text
    }

    /// Picture subtitles (PGS, VobSub) to draw over the video at their own places.
    public var subtitlePictures: [SubtitlePicture] {
        guard let player = session?.player, !player.drawsSubtitles else { return [] }
        return session?.subtitle?.images ?? []
    }

    public var audioOptions: [TrackOption] {
        guard let session else { return [] }
        return session.audioStreams.map { TrackOption(id: $0.id, title: ItemText.trackTitle($0), isSelected: $0 == session.selectedAudio) }
    }

    public var subtitleOptions: [TrackOption] {
        guard let session else { return [] }
        return session.subtitleStreams.map { TrackOption(id: $0.id, title: ItemText.trackTitle($0), isSelected: $0 == session.selectedSubtitle) }
    }

    public var subtitlesOff: Bool { session?.selectedSubtitle == nil }
    public var subtitleOffset: Double { session?.player?.subtitleOffset ?? 0 }
    public private(set) var audioDelay: Double = 0
    public var supportsAudioDelay: Bool { session?.player?.supportsAudioDelay ?? false }

    /// "Skip Intro" / "Skip Credits" while a marker is current.
    public var skipTitle: String? {
        guard let marker = session?.skipMarker else { return nil }
        return switch marker.kind {
        case .intro: "Skip Intro"
        case .credits: "Skip Credits"
        case .commercial: "Skip Ad"
        case .other: "Skip"
        }
    }

    /// The next episode, offered near the end.
    public var nextUp: MediaItem? { session?.nextUp }

    /// Whole seconds until the next episode plays by itself (autoplay on); nil without a countdown.
    public var nextUpCountdown: Int? {
        guard nextUp != nil, let at = session?.nextUpAutoplayAt else { return nil }
        return max(0, Int((at - currentTime).rounded(.up)))
    }

    /// "Intro skipped" for a few seconds after auto-skip jumped over one (with a Watch button).
    public var autoSkippedTitle: String? {
        guard let marker = session?.autoSkipped else { return nil }
        return switch marker.kind {
        case .intro: "Intro skipped"
        case .credits: "Credits skipped"
        case .commercial: "Ad skipped"
        case .other: "Skipped"
        }
    }

    /// Goes back to what auto-skip just jumped over.
    public func watchSkipped() {
        guard let session else { return }
        Task { await session.watchSkipped() }
    }

    /// How the app draws text subtitles (and MPV draws its own).
    public var subtitleStyle: SubtitleStyle { library.settings.subtitleStyle }

    /// How long the controls stay up without input while a video plays (Settings → Playback).
    public var controlsHideDelay: Duration { .seconds(library.settings.controlsHideDelay) }

    /// Hands a changed subtitle style (Settings) to the playing engine.
    public func subtitleStyleChanged() {
        session?.subtitleStyle = library.settings.subtitleStyle
    }

    /// One choice in the quality picker.
    public enum QualityOption: Hashable, Identifiable, Sendable {
        /// The session switches by itself.
        case auto
        case fixed(StreamQuality)
        public var id: String { if case let .fixed(quality) = self { quality.id } else { "auto" } }
    }

    /// The quality picker: Auto, Original, then the server's conversions below the file's bitrate.
    public var qualityOptions: [QualityOption] { [.auto] + (session?.qualityChoices ?? [.original]).map { .fixed($0) } }
    /// A quality chosen by hand shows as chosen at once, while it waits to take over.
    public var selectedQualityOption: QualityOption {
        if let chosen = session?.switchingToQuality { return .fixed(chosen) }
        return session?.isAutoQuality ?? true ? .auto : .fixed(selectedQuality)
    }
    /// What is playing now (in Auto, what Auto picked).
    public var selectedQuality: StreamQuality { session?.quality ?? .original }

    public func selectQualityOption(_ option: QualityOption) {
        switch option {
        case .auto: session?.setAutoQuality(true)
        case let .fixed(quality):
            if session?.isAutoQuality == true, quality == selectedQuality {
                session?.setAutoQuality(false)   // keep what plays, stop switching
            } else {
                selectQuality(quality)
            }
        }
    }

    /// "Auto (Original)", "8 Mbps · 1080p".
    public func title(for option: QualityOption) -> String {
        switch option {
        case .auto: "Auto (\(Self.qualityTitle(selectedQuality)))"
        case let .fixed(quality): Self.qualityTitle(quality)
        }
    }

    /// The stream that will take over, shown underneath the playing one so its first frame is
    /// already up when it does (a layer that only enters the window then flashes black): the one
    /// Auto is preparing, or one opening to replace the current stream (a quality chosen, a track
    /// change on a conversion).
    public var standbyVideoLayer: CALayer? { underneathPlayer?.videoLayer }

    private var underneathPlayer: (any PlayerAdapter)? {
        guard let session else { return nil }
        if let standby = session.standbyPlayer { return standby }
        // Opening the first stream, it is the main layer itself (`videoLayer`).
        return session.player != nil ? session.loadingPlayer : nil
    }

    /// The layer underneath is in a window now.
    public func standbyLayerAttached() {
        guard let player = underneathPlayer else { return }
        Task { await player.videoLayerDidMoveToWindow() }
    }

    /// "Original", "8 Mbps · 1080p".
    public static func qualityTitle(_ quality: StreamQuality) -> String {
        guard let kbps = quality.maxBitrate else { return "Original" }
        let rate = kbps >= 1000 ? "\(kbps / 1000) Mbps" : "\(kbps) kbps"
        return quality.maxHeight.map { "\(rate) · \($0)p" } ?? rate
    }

    /// One sentence on why a conversion failed, for the alert.
    static func qualityFailureReason(_ error: Error) -> String {
        switch error {
        case let PlaybackSession.SessionError.server(.http(status)): "The server refused to convert this file (HTTP \(status))."
        case PlaybackSession.SessionError.server(.serverUnreachable): "The server couldn't be reached."
        case PlaybackSession.SessionError.server(.unsupported): "This server can't convert files."
        case PlaybackSession.SessionError.server: "The server couldn't convert this file."
        case let PlaybackSession.SessionError.playback(playback): "The converted stream wouldn't play (\(playback))."
        default: "The server couldn't convert this file."
        }
    }

    /// After repeated stalls: "Playback keeps pausing to load. Switch to 8 Mbps · 1080p?"
    public var qualitySuggestion: StreamQuality? { session?.suggestedQuality }

    public func dismissQualitySuggestion() { session?.dismissQualitySuggestion() }

    /// Switches to `quality` at the current position (Original plays the file directly again).
    public func selectQuality(_ quality: StreamQuality) {
        guard let session, quality != session.quality || session.isAutoQuality else { return }
        Task {
            do {
                try await session.selectQuality(quality)
            } catch is CancellationError {
                // Replaced by a newer choice (Auto, another quality, a track change): not a failure.
            } catch {
                Self.logger.error("Quality change failed: \(String(describing: error), privacy: .public)")
                library.alert = AlertContent(title: "Couldn't Change Quality",
                                             message: "\(Self.qualityFailureReason(error)) Playback continues as before.")
            }
        }
    }

    /// Engine, file and plan facts for the stats overlay.
    public var stats: [StatsLine] {
        guard let session, let version = session.version else { return [] }
        return PlaybackStats.lines(session: session, version: version, connection: backend?.connectionKind)
    }

    // MARK: Starting

    func start() async {
        await load(request)
    }

    private func load(_ request: PlayRequest) async {
        self.request = request
        phase = .loading
        pendingStart = nil
        let signposter = StreamarrLog.signposter
        let opening = signposter.beginInterval("Open player", id: signposter.makeSignpostID())
        defer { signposter.endInterval("Open player", opening) }
        do {
            let backend = try await signposter.interval("Backend") {
                try await library.backend(for: request.item.serverID)
            }
            self.backend = backend
            let detail = try await signposter.interval("Item detail") {
                try await backend.item(request.item)
            }
            guard !closed else { return }
            item = detail.item
            chapters = detail.chapters
            loadArtwork(for: detail.item)
            pendingStart = request.startAt ?? PlaybackSession.resumePosition(for: detail.item)
            let version = request.versionID.flatMap { id in detail.item.media.first { $0.id == id } }
            let next = await signposter.interval("Next episode") { await nextEpisode(after: detail.item) }
            let session = await signposter.interval("Make session") { await library.playback.makeSession(backend) }
            guard !closed else { return }
            self.session = session
            let settings = library.settings
            let item = detail.item
            session.subtitleStyle = settings.subtitleStyle
            session.subtitleCanvasSize = subtitleCanvasSize
            session.outputRate = settings.matchSampleRate ? SystemOutputSampleRate.shared : nil
            session.onTrackChoice = { choice in settings.remember(choice, for: item) }
            session.onAutoplayNext = { [weak self] _ in
                guard let self else { return }
                // The sleep timer was set to stop here: the next episode doesn't start.
                if self.sleepTimer == .endOfItem { self.sleepTimerFired() } else { self.playNext() }
            }
            var preferences = settings.playbackPreferences(for: item)
            preferences.startQuality = await signposter.interval("Start quality") {
                await startQuality(for: version ?? detail.item.media.first, preferences: preferences, backend: backend)
            }
            guard !closed else { return }
            // From here the session shows the position and takes seeks (also while it opens the file).
            let startAt = pendingStart
            pendingStart = nil
            try await signposter.interval("Session start") {
                try await session.start(detail, version: version, startAt: startAt, next: next, preferences: preferences)
            }
            guard !closed else {
                await session.stop()
                return
            }
            audioDelay = 0
            phase = .ready
            signposter.emitEvent("Player ready")
            loadThumbnails(backend: backend, part: session.part)
            watchSpeed(of: session, server: request.item.serverID)
            watchSystemState()
        } catch {
            guard !closed else { return }
            Self.logger.error("Couldn't start playback: \(String(describing: error), privacy: .public)")
            phase = .failed(Self.alert(for: error, serverName: library.serverName(request.item.serverID)))
        }
    }

    static func alert(for error: Error, serverName: String?) -> AlertContent {
        switch error {
        case let PlaybackSession.SessionError.server(mediaError):
            return .forError(mediaError, serverName: serverName)
        case PlaybackSession.SessionError.noPlayableVersion:
            return AlertContent(title: "Nothing to Play", message: "The server has no playable file for this item.")
        case PlaybackSession.SessionError.playback(.network):
            return AlertContent(title: "Playback Stopped", message: "The connection to the server was lost.", retryTitle: "Try Again")
        case PlaybackSession.SessionError.playback:
            return AlertContent(title: "Can't Play This File", message: "None of Streamarr's players could open this file.")
        default:
            return .forError(error, serverName: serverName)
        }
    }

    public func retry() {
        Task { await load(request) }
    }

    // MARK: Connection speed

    /// In Auto: min(what the connection carries, the title itself). The connection comes from what
    /// earlier titles measured on this server, else a two-second download now. Without Auto: the original.
    private func startQuality(for version: MediaVersion?, preferences: PlaybackSession.Preferences,
                              backend: any MediaServerBackend) async -> StreamQuality {
        guard preferences.autoQuality, let version, let part = version.parts.first else { return .original }
        let choices = StreamQuality.choices(forFileBitrate: version.bitrate)
        guard choices.count > 1 else { return .original }
        let server = request.item.serverID
        var estimate = library.network.estimate(for: server)
        if estimate == nil, let measure = library.playback.measureSpeed,
           let source = try? await backend.playbackSource(for: part) {
            estimate = await measure(source)
            if let estimate { library.network.record(estimate, for: server) }
        }
        let quality = AutoQuality.startQuality(estimate: estimate, choices: choices, fileBitrate: version.bitrate)
        Self.logger.info("Starting on \(quality.id, privacy: .public) (connection \(estimate.map { String(format: "%.1f Mbps", $0 / 1_000_000) } ?? "unknown", privacy: .public))")
        return quality
    }

    /// While playing, what the engine measures keeps the server's estimate current (MPV's figure
    /// drops to nothing when its cache is full, so it isn't used).
    private func watchSpeed(of session: PlaybackSession, server: String) {
        speedTask?.cancel()
        speedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled, let player = session.player, session.state == .playing,
                      player.engine != .mpv, let speed = player.networkSpeed else { continue }
                self.library.network.record(speed, for: server)
            }
        }
    }

    // MARK: Scrubber pictures

    /// The server has scrubber pictures for this file and they have arrived.
    public var hasPreviewThumbnails: Bool { thumbnails != nil }

    /// The scrubber picture for `time`, when the server made them.
    public func previewImage(at time: TimeInterval) -> CGImage? {
        guard let thumbnails, let index = thumbnails.frameIndex(at: time) else { return nil }
        if let cached = thumbnailCache[index] { return cached }
        guard let data = thumbnails.imageData(at: index),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if thumbnailCache.count > 120 { thumbnailCache.removeAll(keepingCapacity: true) }
        thumbnailCache[index] = image
        return image
    }

    /// Downloads the file's scrubber pictures in the background; playback never waits for them.
    private func loadThumbnails(backend: any MediaServerBackend, part: MediaPart?) {
        thumbnailTask?.cancel()
        thumbnails = nil
        thumbnailCache = [:]
        guard let part, part.hasPreviewThumbnails else { return }
        thumbnailTask = Task { [weak self] in
            do {
                let thumbnails = try await backend.previewThumbnails(for: part)
                guard !Task.isCancelled else { return }
                self?.thumbnails = thumbnails
            } catch {
                Self.logger.info("No preview thumbnails: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Transport

    public func togglePlayPause() {
        guard let session else { return }
        lastToggle = Date()
        if session.state == .playing || session.state == .buffering { session.pause() } else { session.play() }
    }

    public func play() { session?.play() }
    public func pause() { session?.pause() }

    /// The app went to the background (the TV button, another app): pause, so the position is
    /// reported and the film waits where it was. An app that isn't showing never keeps playing video.
    public func pauseForBackground() {
        guard let session, session.state == .playing || session.state == .buffering else { return }
        Self.logger.info("Paused: the app went to the background")
        session.pause()
    }

    // MARK: The system (Now Playing, screen saver)

    /// While open: Now Playing follows the player, and the screen stays on while it plays.
    private func watchSystemState() {
        nowPlaying.activate(.init(
            play: { [weak self] in self?.play() },
            pause: { [weak self] in self?.pause() },
            toggle: { [weak self] in
                guard let self, Date().timeIntervalSince(self.lastToggle) > 0.4 else { return }
                self.togglePlayPause()
            },
            seek: { [weak self] time in self?.seek(to: time) },
            skip: { [weak self] seconds in self?.seek(by: seconds) }
        ))
        guard systemTask == nil else { return }
        systemTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.publishSystemState()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        #if os(iOS) || os(tvOS)
        watchAudioInterruptions()
        #endif
    }

    #if os(iOS) || os(tvOS)
    /// Another app's audio (a call, Siri), or on iPhone the output disappearing (headphones
    /// unplugged): pause rather than play on silently or out of the TV's speakers.
    private func watchAudioInterruptions() {
        interruptionTasks = [Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard raw.flatMap(AVAudioSession.InterruptionType.init) == .began else { continue }
                Self.logger.info("Paused: audio interrupted")
                self?.pause()
            }
        }]
        #if os(iOS)
        // Not on Apple TV: the HDMI route is rebuilt when the TV switches mode (Dolby Vision,
        // frame rate) as a film starts, and that must not pause it.
        interruptionTasks.append(Task { [weak self] in
            for await note in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                guard raw.flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable else { continue }
                Self.logger.info("Paused: the audio output went away")
                self?.pause()
            }
        })
        #endif
    }
    #endif

    private func publishSystemState() {
        if sleepTimer == .endOfItem, session?.state == .ended { sleepTimerFired() }
        let active = session.map { [.playing, .buffering, .loading].contains($0.state) } ?? false
        ScreenAwake.hold(active)
        guard item != nil else { return }
        nowPlaying.update(.init(title: title, subtitle: subtitle, duration: duration,
                                position: currentTime, playing: isPlaying))
    }

    private func stopSystemState() {
        systemTask?.cancel()
        systemTask = nil
        interruptionTasks.forEach { $0.cancel() }
        interruptionTasks = []
        artworkTask?.cancel()
        nowPlaying.clear()
        ScreenAwake.hold(false)
    }

    /// The poster (the episode's still for an episode) for Control Center.
    private func loadArtwork(for item: MediaItem) {
        artworkTask?.cancel()
        nowPlaying.setArtwork(nil)
        guard let url = library.imageURL(item.primaryImage ?? item.backdrop, serverID: item.id.serverID, width: 600, height: 900) else { return }
        artworkTask = Task { [weak self] in
            let image = await ImagePipeline.shared.image(for: url, maxPixelSize: 900)
            guard !Task.isCancelled else { return }
            self?.nowPlaying.setArtwork(image)
        }
    }

    public func seek(to time: TimeInterval) {
        let target = min(max(0, time), max(0, duration - 1))
        if pendingStart != nil { return pendingStart = target }   // not started yet: start there
        guard let session else { return }
        Task { await session.seek(to: target) }
    }

    public func seek(by seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    public func skip() {
        guard let session else { return }
        Task { await session.skip() }
    }

    public func dismissNextUp() { session?.dismissNextUp() }

    /// Plays the offered next episode in place.
    public func playNext() {
        guard let next = nextUp else { return }
        Task {
            await finishCurrent()
            await load(PlayRequest(item: next.id))
        }
    }

    // MARK: Tracks

    public func selectAudio(_ id: String) {
        guard let session, let stream = session.audioStreams.first(where: { $0.id == id }) else { return }
        Task {
            do {
                try await session.selectAudio(stream)
            } catch {
                library.alert = Self.alert(for: error, serverName: nil)
            }
        }
    }

    /// nil turns subtitles off.
    public func selectSubtitle(_ id: String?) {
        guard let session else { return }
        let stream = id.flatMap { id in session.subtitleStreams.first { $0.id == id } }
        Task {
            do {
                try await session.selectSubtitle(stream)
            } catch {
                library.alert = AlertContent(title: "Subtitle Unavailable", message: "Couldn't load this subtitle.")
            }
        }
    }

    /// The picture's size on screen in pixels: styled (ASS) subtitles are drawn at that size.
    public func setSubtitleCanvas(_ pixels: CGSize) {
        guard pixels.width >= 1, pixels.height >= 1, pixels != subtitleCanvasSize else { return }
        subtitleCanvasSize = pixels
        session?.subtitleCanvasSize = pixels
    }

    @ObservationIgnored private var subtitleCanvasSize: CGSize?

    /// Off → each subtitle in turn → off (the `s` key).
    public func cycleSubtitles() {
        let options = subtitleOptions
        guard !options.isEmpty else { return }
        guard let current = options.firstIndex(where: \.isSelected) else { return selectSubtitle(options[0].id) }
        selectSubtitle(current + 1 < options.count ? options[current + 1].id : nil)
    }

    /// Each audio track in turn (the `a` key).
    public func cycleAudio() {
        let options = audioOptions
        guard options.count > 1 else { return }
        let current = options.firstIndex(where: \.isSelected) ?? -1
        selectAudio(options[(current + 1) % options.count].id)
    }

    public func setSubtitleOffset(_ seconds: Double) {
        session?.setSubtitleOffset(seconds)
    }

    public func setAudioDelay(_ seconds: Double) {
        audioDelay = seconds
        session?.setAudioDelay(seconds)
    }

    /// Sizes an engine's `videoLayer` to the player view (the engines letterbox themselves).
    public static func layoutVideo(_ layer: CALayer, bounds: CGRect, scale: CGFloat) {
        VideoLayout.apply(layer, bounds: bounds, scale: scale)
    }

    /// The video layer is in a window now (the native engine re-shows its frame).
    public func videoLayerAttached() {
        guard let player = session?.player ?? session?.loadingPlayer else { return }
        Task { await player.videoLayerDidMoveToWindow() }
    }

    // MARK: Debug diagnostics

    /// Debug builds on macOS: where `saveDiagnostics` writes (the developer folder the sandbox may
    /// write to). nil in Release.
    public static var diagnosticsDirectory: URL? {
        DeveloperSession.liveDirectory?.appendingPathComponent("player-diagnostics", isDirectory: true)
    }

    /// Writes the stats, the engine's log and `extraFiles` (a window capture) into a new folder
    /// under `diagnosticsDirectory`. Returns the folder.
    public func saveDiagnostics(extraFiles: [String: Data] = [:]) throws -> URL? {
        guard let base = Self.diagnosticsDirectory else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let folder = base.appendingPathComponent(stamp, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var report = "\(item?.title ?? request.item.key) at \(String(format: "%.1f", currentTime)) s, state \(String(describing: session?.state))\n\n"
        report += stats.map { "\($0.label): \($0.value)" }.joined(separator: "\n")
        if let layer = videoLayer {
            report += "\n\nVideo layer: frame \(layer.frame) superlayer \(layer.superlayer != nil) hidden \(layer.isHidden) opacity \(layer.opacity)"
            if let metal = layer as? CAMetalLayer {
                report += " drawable \(metal.drawableSize) format \(metal.pixelFormat.rawValue)"
                #if os(macOS)
                report += " edr \(metal.wantsExtendedDynamicRangeContent)"
                #endif
                report += " colorspace \(metal.colorspace.flatMap { $0.name as String? } ?? "nil")"
            }
            report += " contentsScale \(layer.contentsScale)"
            // What sits around the video: layers above it or effects on its ancestors keep the
            // system from showing it directly (it is composited instead, where frames can drop).
            report += "\nLayer tree (video first, then each ancestor; siblings drawn above it):"
            var current: CALayer = layer
            var depth = 0
            while depth < 30 {
                report += "\n  " + Self.describe(current)
                if let parent = current.superlayer {
                    let siblings = parent.sublayers ?? []
                    if let index = siblings.firstIndex(where: { $0 === current }), index + 1 < siblings.count {
                        for above in siblings[(index + 1)...] { report += "\n      above: " + Self.describe(above) }
                    }
                    current = parent
                    depth += 1
                } else {
                    break
                }
            }
        }
        report += DisplayDiagnostics.report()
        try Data(report.utf8).write(to: folder.appendingPathComponent("report.txt"))
        try Data((session?.player?.engineLog ?? []).joined(separator: "\n").utf8).write(to: folder.appendingPathComponent("engine-log.txt"))
        for (name, data) in extraFiles { try data.write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    /// One layer for the diagnostics layer tree: type, frame, and whatever affects compositing.
    private static func describe(_ layer: CALayer) -> String {
        var parts = ["\(type(of: layer))", "frame \(layer.frame)"]
        if layer.isHidden { parts.append("HIDDEN") }
        if layer.opacity < 1 { parts.append("opacity \(layer.opacity)") }
        if !layer.isOpaque, layer.backgroundColor != nil { parts.append("background \(layer.backgroundColor.map { "\($0.components ?? [])" } ?? "")") }
        if layer.masksToBounds { parts.append("masksToBounds") }
        if layer.cornerRadius > 0 { parts.append("cornerRadius \(layer.cornerRadius)") }
        if layer.mask != nil { parts.append("MASK") }
        if layer.shadowOpacity > 0 { parts.append("shadow") }
        if !CATransform3DIsIdentity(layer.transform) { parts.append("transform") }
        if layer.compositingFilter != nil { parts.append("compositingFilter \(String(describing: layer.compositingFilter!))") }
        #if os(macOS)
        if let filters = layer.filters, !filters.isEmpty { parts.append("filters \(filters.count)") }
        if let filters = layer.backgroundFilters, !filters.isEmpty { parts.append("backgroundFilters \(filters.count)") }
        #endif
        if layer.contents != nil { parts.append("has contents") }
        if let count = layer.sublayers?.count, count > 0 { parts.append("\(count) sublayers") }
        return parts.joined(separator: ", ")
    }

    // MARK: Sleep timer

    /// Stops playback and leaves the player after a while, or when the current title ends. Wall-clock
    /// time (pausing doesn't stop it); it carries over to the next episode when autoplay plays one.
    public enum SleepTimer: Hashable, Sendable, Identifiable {
        case minutes(Int)
        /// At the end of the current episode or film: autoplay doesn't start the next one.
        case endOfItem

        public var id: String { if case let .minutes(minutes) = self { "\(minutes)" } else { "end" } }
        public static let choices: [SleepTimer] = [.minutes(15), .minutes(30), .minutes(45), .minutes(60), .minutes(90), .minutes(120), .endOfItem]
    }

    /// How long before the timer ends the "Sleep Timer" prompt appears, with Keep Watching.
    public static let sleepWarningLead: TimeInterval = 60

    public private(set) var sleepTimer: SleepTimer?
    /// When a timed sleep timer ends.
    public private(set) var sleepDeadline: Date?
    /// A timed sleep timer is in its last minute.
    private var sleepWarningDue = false
    @ObservationIgnored private var sleepTask: Task<Void, Never>?

    public func setSleepTimer(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = timer
        sleepWarningDue = false
        guard case let .minutes(minutes) = timer else { return sleepDeadline = nil }
        let length = TimeInterval(minutes * 60)
        let deadline = Date().addingTimeInterval(length)
        sleepDeadline = deadline
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, length - Self.sleepWarningLead)))
            guard !Task.isCancelled else { return }
            self?.sleepWarningDue = true
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.sleepTimerFired()
        }
    }

    /// The prompt shows: the last minute of a timed timer, or for "end of episode" from the next-up
    /// point (final credits) or the last minute.
    public var showsSleepWarning: Bool {
        switch sleepTimer {
        case .none: false
        case .minutes: sleepWarningDue
        case .endOfItem: nextUp != nil || (duration > 0 && duration - currentTime <= Self.sleepWarningLead)
        }
    }

    /// "End of Episode" or "End of Movie", for the menu and the prompt.
    public var endOfItemTitle: String { item?.type == .episode ? "End of Episode" : "End of Movie" }

    /// Time's up: pause, then leave the player (reporting the position, as Back would).
    private func sleepTimerFired() {
        guard !closed else { return }
        Self.logger.info("Sleep timer ended: closing the player")
        sleepTask?.cancel()
        sleepTask = nil
        session?.pause()
        close()
    }

    // MARK: Closing

    /// Reports the final position, updates the cache's watch state, and dismisses the player.
    public func close() {
        guard !closed else { return }
        closed = true
        thumbnailTask?.cancel()
        speedTask?.cancel()
        sleepTask?.cancel()
        stopSystemState()
        library.playerDidClose(self)
        Task { await finishCurrent() }
    }

    /// Stops without telling the server (sign-out, or another title replacing this one).
    func closeWithoutReporting() {
        closed = true
        thumbnailTask?.cancel()
        speedTask?.cancel()
        sleepTask?.cancel()
        stopSystemState()
        session?.player?.stop()
    }

    private func finishCurrent() async {
        guard let session, let item = session.detail?.item else { return }
        // The engine's own clock: the session's copy lags by up to one event.
        let position = session.player?.currentTime ?? session.currentTime
        let length = session.player?.duration ?? session.duration ?? item.duration ?? 0
        let ended = session.player?.state == .ended || session.state == .ended
        await session.stop()
        self.session = nil
        await library.recordPlayback(of: item, position: position, duration: length, ended: ended)
    }

    // MARK: Next episode

    /// The episode after `item` in the cache: the next in its season, else the first of the next season.
    private func nextEpisode(after item: MediaItem) async -> MediaItem? {
        guard item.type == .episode, let season = item.parentID, let index = item.index else { return nil }
        let store = library.store
        if let next = try? await store.children(of: season).first(where: { ($0.index ?? 0) > index }) {
            return next
        }
        guard let show = item.grandparentID, let seasonNumber = item.parentIndex,
              let seasons = try? await store.children(of: show) else { return nil }
        for later in seasons where (later.index ?? 0) > seasonNumber {
            if let first = try? await store.children(of: later.id).first { return first }
        }
        return nil
    }
}

extension LibraryModel {
    /// After playback: the cache shows the new watch state straight away, and the server's own
    /// view (it applied our progress reports) arrives with a sync shortly after.
    func recordPlayback(of item: MediaItem, position: TimeInterval, duration: TimeInterval, ended: Bool) async {
        let finished = ended || (duration > 0 && position >= duration * 0.9)
        do {
            if finished {
                try await store.updateWatchState(item.id, playCount: (item.playCount ?? 0) + 1, resumePosition: nil, lastPlayedAt: Date())
            } else if position >= 5 {
                try await store.updateWatchState(item.id, playCount: item.playCount, resumePosition: position, lastPlayedAt: Date())
            }
        } catch {
            Self.logger.error("Couldn't update watch state: \(String(describing: error), privacy: .public)")
        }
        cacheChanged()
        let serverID = item.id.serverID
        Task {
            try? await Task.sleep(for: .seconds(3))
            if let backend = connectedBackend(for: serverID) { sync.sync(backend) }
        }
    }
}

/// One picture of a picture-based subtitle (PGS, VobSub, DVB), with its forced flag, for the apps
/// (which don't import PlaybackKit).
public typealias SubtitlePicture = SubtitleImage
