import Foundation
import MediaCore
import Observation
import os

/// Owns one viewing: plans it (`PlaybackPlanner`: engine, tracks, video and audio handling), opens
/// it in the planned engine (falling back to the next one if that fails), resumes, applies offsets,
/// reports progress to the server, and raises the skip and next-episode prompts from markers.
///
/// Tracks are chosen by the planner in the backend's terms (`MediaStream`s), then mapped to the
/// engine's tracks by position: the n-th audio stream of the file is the engine's n-th audio track.
/// Sidecar subtitles map by stream ID.
@MainActor
@Observable
public final class PlaybackSession {
    /// Track choices to apply when playback starts (remembered per series or globally; M5 stores them).
    public struct Preferences: Sendable, Equatable {
        public var audioLanguage: String?
        /// nil: subtitles off.
        public var subtitleLanguage: String?
        public var subtitleOffset: Double

        public init(audioLanguage: String? = nil, subtitleLanguage: String? = nil, subtitleOffset: Double = 0) {
            self.audioLanguage = audioLanguage
            self.subtitleLanguage = subtitleLanguage
            self.subtitleOffset = subtitleOffset
        }
    }

    /// What the user just chose, for remembering (`onTrackChoice`).
    public struct TrackChoice: Sendable, Equatable {
        public var audioLanguage: String?
        public var subtitleLanguage: String?
        public var subtitlesOn: Bool
        public var subtitleOffset: Double
    }

    public enum SessionError: Error, Equatable, Sendable {
        case noPlayableVersion
        case playback(PlaybackError)
        case server(MediaError)
    }

    // MARK: State

    public private(set) var player: (any PlayerAdapter)?
    /// The engine opening the file, before it becomes `player`: the view shows its video layer
    /// already, so the layer is in a window before the first frame arrives (a frame sent to a layer
    /// outside a window is never shown, and showing it later costs a seek).
    public private(set) var loadingPlayer: (any PlayerAdapter)?
    public private(set) var detail: MediaItemDetail?
    public private(set) var version: MediaVersion?
    public private(set) var part: MediaPart?
    public private(set) var engine: EngineChoice?
    /// How the current file plays: engine, Dolby Vision/HDR handling, audio mode, notes (stats overlay).
    public private(set) var plan: PlaybackPlan?
    /// Engines that failed to open the current part before `engine` did, and why, in order
    /// (stats overlay: a fallback must never be silent).
    public private(set) var engineFailures: [(engine: EngineChoice, error: PlaybackError)] = []
    public private(set) var audioStreams: [MediaStream] = []
    /// Only the subtitles the current engine can show (`SubtitlePolicy`).
    public private(set) var subtitleStreams: [MediaStream] = []
    public private(set) var selectedAudio: MediaStream?
    public private(set) var selectedSubtitle: MediaStream?
    /// Show a "Skip intro" / "Skip credits" button while set.
    public private(set) var skipMarker: Marker?
    /// Offer the next episode while set (from the final credits, or the last 30 s without markers).
    public private(set) var nextUp: MediaItem?
    /// The player's state, position and length, kept current from its events (for the UI).
    public private(set) var state: PlayerState = .idle
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval?
    /// The subtitle text the app should draw now (engines with `drawsSubtitles == false`).
    public private(set) var subtitle: SubtitleText?
    /// Called whenever the user changes tracks or the subtitle offset.
    public var onTrackChoice: (@MainActor (TrackChoice) -> Void)?

    private let backend: any MediaServerBackend
    private let makePlayer: @MainActor (EngineChoice) throws -> any PlayerAdapter
    private let environment: PlaybackEnvironment
    private var facts: MediaFacts?
    /// Engines that couldn't open the current part: later re-plans (track switches) leave them out.
    private var failedEngines: Set<EngineChoice> = []
    /// Bumped by every subtitle selection, so a slow one (a sidecar download) can't win over a newer one.
    private var subtitleRequest = 0
    private var plannerPreferences = PlaybackPreferences()
    private let now: @MainActor () -> TimeInterval
    private let timelineInterval: TimeInterval
    private var next: MediaItem?
    private var playbackSessionID: String?
    private var lastReport: TimeInterval?
    private var eventTask: Task<Void, Never>?
    private var dismissedMarker: Marker?
    private var nextUpDismissed = false
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Session")

    /// - Parameters:
    ///   - environment: the device's capabilities, display and audio route, for the planner.
    ///   - makePlayer: builds the engine the plan chose. Throwing `PlaybackError` moves on to the
    ///     plan's next engine.
    ///   - timelineInterval: progress reports while playing (the brief: every 10 s).
    public init(backend: any MediaServerBackend,
                environment: PlaybackEnvironment = .conservative(platform: .current),
                timelineInterval: TimeInterval = 10,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                makePlayer: @escaping @MainActor (EngineChoice) throws -> any PlayerAdapter) {
        self.backend = backend
        self.environment = environment
        self.timelineInterval = timelineInterval
        self.now = now
        self.makePlayer = makePlayer
    }

    /// The current file's picture width ÷ height: the video stream's size, else the version's, else
    /// the backend's (rounded) aspect ratio. nil for audio-only files or when nothing is known.
    public var videoAspectRatio: Double? {
        guard let version else { return nil }
        let video = part?.streams.first { $0.kind == .video }
        if let width = video?.width ?? version.width, let height = video?.height ?? version.height, width > 0, height > 0 {
            return Double(width) / Double(height)
        }
        return version.aspectRatio.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Where to start: the saved position, unless it is in the first 5 s or the last 5 %
    /// (that's "start over" or "already finished").
    public static func resumePosition(for item: MediaItem) -> TimeInterval {
        guard let position = item.resumePosition, position >= 5 else { return 0 }
        if let duration = item.duration, duration > 0, position >= duration * 0.95 { return 0 }
        return position
    }

    // MARK: Starting

    /// Loads `detail` (from `MediaServerBackend.item`) and starts playing.
    /// - Parameters:
    ///   - version: defaults to the first version.
    ///   - startAt: defaults to `resumePosition(for:)`.
    ///   - next: the next episode, for the next-up prompt.
    public func start(_ detail: MediaItemDetail, version: MediaVersion? = nil, startAt: TimeInterval? = nil,
                      next: MediaItem? = nil, preferences: Preferences = Preferences()) async throws {
        stopObserving()
        guard let version = version ?? detail.item.media.first, let part = version.parts.first else {
            throw SessionError.noPlayableVersion
        }
        self.detail = detail
        self.version = version
        self.part = part
        self.next = next
        skipMarker = nil
        nextUp = nil
        dismissedMarker = nil
        nextUpDismissed = false

        audioStreams = part.streams.filter { $0.kind == .audio }
        failedEngines = []
        engineFailures = []
        let facts = MediaFacts(version: version, part: part)
        self.facts = facts
        plannerPreferences = PlaybackPreferences(audioLanguage: preferences.audioLanguage,
                                                 subtitleLanguage: preferences.subtitleLanguage)
        let plan = PlaybackPlanner.plan(facts, environment: environment, preferences: plannerPreferences)
        try await open(plan, at: startAt ?? Self.resumePosition(for: detail.item), selection: TrackSelection(),
                       subtitleOffset: preferences.subtitleOffset)
        player?.play()
    }

    /// Opens the part in the plan's engine at `position` and applies the plan's tracks. If the
    /// engine can't open it, re-plans without that engine and tries the next one; the error is
    /// thrown only when no engine is left (or the failure is the network's, which every engine shares).
    private func open(_ plan: PlaybackPlan, at position: TimeInterval, selection: TrackSelection,
                      subtitleOffset: Double) async throws {
        guard let part, let facts else { throw SessionError.noPlayableVersion }
        player?.stop()
        let source: PlaybackSource
        do {
            source = try await backend.playbackSource(for: part)
        } catch let error as MediaError {
            throw SessionError.server(error)
        }
        playbackSessionID = source.playSessionID
        let sidecars = part.streams.compactMap { stream -> SidecarSubtitle? in
            guard stream.isExternal, let url = backend.subtitleURL(for: stream) else { return nil }
            return SidecarSubtitle(id: stream.id, url: url, format: stream.format ?? stream.codec ?? "", language: stream.languageTag ?? stream.languageCode,
                                   title: stream.displayTitle)
        }

        var plan = plan
        // The plan for the next engine after `plan.engine` failed with `error`; throws when there is none.
        func fallback(after error: PlaybackError) throws -> PlaybackPlan {
            failedEngines.insert(plan.engine)
            engineFailures.append((plan.engine, error))
            let remaining = plannerEnvironment
            let next = PlaybackPlanner.plan(facts, environment: remaining, preferences: plannerPreferences, choice: selection)
            guard error.allowsEngineFallback, !remaining.device.engines.isEmpty, !failedEngines.contains(next.engine) else {
                throw SessionError.playback(error)
            }
            Self.logger.error("""
                \(plan.engine.rawValue, privacy: .public) couldn't open the file (\(String(describing: error), privacy: .public)); \
                trying \(next.engine.rawValue, privacy: .public)
                """)
            return next
        }
        while true {
            let player: any PlayerAdapter
            do {
                player = try makePlayer(plan.engine)
            } catch let error as PlaybackError {
                plan = try fallback(after: error)
                continue
            }
            loadingPlayer = player
            do {
                try await player.load(PlayerSource(source: source, sidecarSubtitles: sidecars, plan: plan,
                                                   videoAspectRatio: videoAspectRatio), startAt: position)
            } catch let error as PlaybackError {
                loadingPlayer = nil
                player.stop()
                plan = try fallback(after: error)
                continue
            } catch {
                loadingPlayer = nil
                throw error
            }
            loadingPlayer = nil
            await adopt(player, plan: plan, part: part, subtitleOffset: subtitleOffset)
            return
        }
    }

    /// The environment for planning the current part: without the engines that couldn't open it.
    private var plannerEnvironment: PlaybackEnvironment {
        var remaining = environment
        remaining.device.engines.subtract(failedEngines)
        return remaining
    }

    /// Makes `player` the session's player and applies the plan's tracks.
    private func adopt(_ player: any PlayerAdapter, plan: PlaybackPlan, part: MediaPart, subtitleOffset: Double) async {
        self.player = player
        self.plan = plan
        engine = plan.engine
        state = player.state
        currentTime = player.currentTime
        duration = player.duration
        subtitle = nil
        let offered = Set(plan.subtitles.offered)
        subtitleStreams = part.streams.filter { $0.kind == .subtitle && offered.contains($0.id) }
        let audio = plan.audio.flatMap { audio in audioStreams.first { $0.id == audio.streamID } }
        if let audio { selectAudioTrack(audio, on: player) }
        selectedAudio = audio
        player.setSubtitleOffset(subtitleOffset)
        let subtitle = plan.subtitles.streamID.flatMap { id in subtitleStreams.first { $0.id == id } }
        try? await selectSubtitleTrack(subtitle, on: player)
        observe(player)
    }

    // MARK: Transport

    public func play() { player?.play() }
    public func pause() { player?.pause() }

    public func seek(to time: TimeInterval) async {
        await player?.seek(to: time)
    }

    /// Jumps past the marker currently offered.
    public func skip() async {
        guard let marker = skipMarker else { return }
        dismissedMarker = marker
        skipMarker = nil
        await seek(to: marker.end)
    }

    public func dismissNextUp() {
        nextUpDismissed = true
        nextUp = nil
    }

    /// Reports the final position and releases the player.
    public func stop() async {
        guard let player else { return }
        stopObserving()
        await report(.stopped, position: player.currentTime)
        player.stop()
        self.player = nil
        state = .idle
        subtitle = nil
    }

    // MARK: Tracks

    /// Switching to audio the current engine can't play (DTS while on AVPlayer) re-plans with that
    /// track and reopens the file in the engine the new plan picks, at the same position.
    public func selectAudio(_ stream: MediaStream) async throws {
        guard let player, let engine, let facts else { return }
        let selection = TrackSelection(audio: stream.id, subtitle: selectedSubtitle.map { .stream($0.id) } ?? .off)
        if PlaybackPlanner.engine(engine, plays: stream.id, in: facts) {
            selectAudioTrack(stream, on: player)
            selectedAudio = stream
            // The same engine, so the plan for it alone: its audio part now describes this track.
            var current = environment
            current.device.engines = [engine]
            plan = PlaybackPlanner.plan(facts, environment: current, preferences: plannerPreferences, choice: selection)
        } else {
            Self.logger.info("Audio \(stream.codec ?? "?", privacy: .public) can't play in \(engine.rawValue, privacy: .public); reopening")
            let plan = PlaybackPlanner.plan(facts, environment: plannerEnvironment, preferences: plannerPreferences, choice: selection)
            try await open(plan, at: player.currentTime, selection: selection, subtitleOffset: player.subtitleOffset)
            self.player?.play()
        }
        rememberChoice()
    }

    /// nil turns subtitles off.
    public func selectSubtitle(_ stream: MediaStream?) async throws {
        guard let player else { return }
        try await selectSubtitleTrack(stream, on: player)
        rememberChoice()
    }

    public func setSubtitleOffset(_ seconds: Double) {
        player?.setSubtitleOffset(seconds)
        rememberChoice()
    }

    /// Positive values play audio later. Ignored by engines without support (`supportsAudioDelay`).
    public func setAudioDelay(_ seconds: Double) {
        player?.setAudioDelay(seconds)
    }

    private func selectAudioTrack(_ stream: MediaStream, on player: any PlayerAdapter) {
        guard let index = audioStreams.firstIndex(of: stream) else { return }
        let tracks = player.availableAudioTracks
        if tracks.indices.contains(index) { player.selectAudioTrack(tracks[index].id) }
    }

    private func selectSubtitleTrack(_ stream: MediaStream?, on player: any PlayerAdapter) async throws {
        subtitleRequest += 1
        let request = subtitleRequest
        guard let stream else {
            try await player.selectSubtitleTrack(nil)
            if request == subtitleRequest { selectedSubtitle = nil }
            return
        }
        let trackID: TrackID?
        if stream.isExternal {
            trackID = TrackID(rawValue: "sidecar-\(stream.id)")
        } else {
            let embedded = subtitleStreams.filter { !$0.isExternal }
            let tracks = player.availableSubtitleTracks.filter { !$0.isExternal }
            trackID = embedded.firstIndex(of: stream).flatMap { tracks.indices.contains($0) ? tracks[$0].id : nil }
        }
        guard let trackID, player.availableSubtitleTracks.contains(where: { $0.id == trackID }) else {
            throw SessionError.playback(.cannotOpen("subtitle not available"))
        }
        do {
            try await player.selectSubtitleTrack(trackID)
        } catch let error as PlaybackError {
            throw SessionError.playback(error)
        }
        // A newer selection (or another engine) came while this one loaded: that one stands.
        guard request == subtitleRequest, self.player === player else { return }
        selectedSubtitle = stream
    }

    private func rememberChoice() {
        onTrackChoice?(TrackChoice(audioLanguage: selectedAudio.flatMap { $0.languageTag ?? $0.languageCode },
                                   subtitleLanguage: selectedSubtitle.flatMap { $0.languageTag ?? $0.languageCode },
                                   subtitlesOn: selectedSubtitle != nil, subtitleOffset: player?.subtitleOffset ?? 0))
    }

    // MARK: Events

    private func observe(_ player: any PlayerAdapter) {
        eventTask?.cancel()
        let events = player.events
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
    }

    private func stopObserving() {
        eventTask?.cancel()
        eventTask = nil
    }

    /// Reacts to one engine event. Internal so tests can drive it step by step.
    func handle(_ event: PlayerEvent) async {
        guard let player else { return }
        switch event {
        case let .state(newState): state = newState
        case let .time(time): currentTime = time
        case let .seeked(time): currentTime = time
        case let .duration(value): duration = value
        case let .subtitle(text): subtitle = text
        case .tracksChanged: break
        }
        switch event {
        case .state(.playing):
            await report(.playing, position: player.currentTime)
        case .state(.paused):
            await report(.paused, position: player.currentTime)
        case .state(.buffering):
            await report(.buffering, position: player.currentTime)
        case .state(.ended):
            await report(.stopped, position: player.duration ?? player.currentTime)
            if next != nil, !nextUpDismissed { nextUp = next }
        case let .time(time):
            updatePrompts(at: time)
            if player.state == .playing, let lastReport, now() - lastReport >= timelineInterval {
                await report(.playing, position: time)
            }
        case let .seeked(time):
            updatePrompts(at: time)
            let state: PlaybackProgress.State = player.state == .playing ? .playing : .paused
            await report(state, position: time)
        default:
            break
        }
    }

    private func updatePrompts(at time: TimeInterval) {
        let markers = detail?.markers ?? []
        let duration = player?.duration ?? detail?.item.duration
        let finalCredits = markers.last { $0.kind == .credits && $0.isFinal } ?? markers.last { $0.kind == .credits }

        // Next episode: at the final credits, or the last 30 s when there are no credits markers.
        let nextUpStart = finalCredits?.start ?? duration.map { $0 - 30 }
        if let next, !nextUpDismissed, let nextUpStart, time >= nextUpStart {
            nextUp = next
        } else if nextUp != nil, let nextUpStart, time < nextUpStart {
            nextUp = nil
        }

        let current = markers.first { marker in
            marker.start <= time && time < marker.end - 1
                && marker != dismissedMarker
                && !(marker == finalCredits && next != nil)   // the next-up prompt replaces "skip credits"
                && [.intro, .credits, .commercial].contains(marker.kind)
        }
        if current != skipMarker { skipMarker = current }
        if let dismissedMarker, !(dismissedMarker.start <= time && time < dismissedMarker.end) { self.dismissedMarker = nil }
    }

    private func report(_ state: PlaybackProgress.State, position: TimeInterval) async {
        guard let item = detail?.item else { return }
        lastReport = now()
        let duration = player?.duration ?? item.duration ?? 0
        do {
            try await backend.reportProgress(PlaybackProgress(item: item.id, state: state, position: position,
                                                              duration: duration, playSessionID: playbackSessionID))
        } catch {
            // Progress is best effort: never interrupt playback for it.
            Self.logger.error("Progress report failed: \(String(describing: error), privacy: .public)")
        }
    }
}
