import Foundation
import MediaCore
import Observation
import os

/// Owns one viewing: picks the version and audio track, chooses the engine, resumes, applies
/// remembered tracks and offsets, reports progress to the server, and raises the skip and
/// next-episode prompts from markers.
///
/// Tracks are chosen here in the backend's terms (`MediaStream`s), then mapped to the engine's
/// tracks by position: the n-th audio stream of the file is the engine's n-th audio track. Sidecar
/// subtitles map by stream ID.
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
    public private(set) var detail: MediaItemDetail?
    public private(set) var version: MediaVersion?
    public private(set) var part: MediaPart?
    public private(set) var engine: EngineChoice?
    public private(set) var audioStreams: [MediaStream] = []
    /// Only the subtitles the current engine can show (`SubtitlePolicy`).
    public private(set) var subtitleStreams: [MediaStream] = []
    public private(set) var selectedAudio: MediaStream?
    public private(set) var selectedSubtitle: MediaStream?
    /// Show a "Skip intro" / "Skip credits" button while set.
    public private(set) var skipMarker: Marker?
    /// Offer the next episode while set (from the final credits, or the last 30 s without markers).
    public private(set) var nextUp: MediaItem?
    /// Called whenever the user changes tracks or the subtitle offset.
    public var onTrackChoice: (@MainActor (TrackChoice) -> Void)?

    private let backend: any MediaServerBackend
    private let makePlayer: @MainActor (EngineChoice) throws -> any PlayerAdapter
    private let device: DeviceCapabilities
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
    ///   - makePlayer: builds the engine `EngineSelector` chose.
    ///   - timelineInterval: progress reports while playing (the brief: every 10 s).
    public init(backend: any MediaServerBackend, device: DeviceCapabilities = DeviceCapabilities(),
                timelineInterval: TimeInterval = 10,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                makePlayer: @escaping @MainActor (EngineChoice) throws -> any PlayerAdapter) {
        self.backend = backend
        self.device = device
        self.timelineInterval = timelineInterval
        self.now = now
        self.makePlayer = makePlayer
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
        let audio = audioStreams.first { Language.same($0.languageTag ?? $0.languageCode, preferences.audioLanguage) }
            ?? audioStreams.first(where: \.selected) ?? audioStreams.first(where: \.isDefault) ?? audioStreams.first
        let engine = EngineSelector.choose(version: version, part: part, audio: audio, device: device)
        let subtitle = preferences.subtitleLanguage.flatMap { language in
            Self.offeredSubtitles(part, on: engine).first { Language.same($0.languageTag ?? $0.languageCode, language) && !$0.forced }
                ?? Self.offeredSubtitles(part, on: engine).first { Language.same($0.languageTag ?? $0.languageCode, language) }
        }
        try await open(engine: engine, at: startAt ?? Self.resumePosition(for: detail.item), audio: audio,
                       subtitle: subtitle, subtitleOffset: preferences.subtitleOffset)
        player?.play()
    }

    private static func offeredSubtitles(_ part: MediaPart, on engine: EngineChoice) -> [MediaStream] {
        part.streams.filter { SubtitlePolicy.isOffered($0, on: engine) }
    }

    /// Creates the engine, loads the part at `position` and applies the tracks.
    private func open(engine: EngineChoice, at position: TimeInterval, audio: MediaStream?, subtitle: MediaStream?,
                      subtitleOffset: Double) async throws {
        guard let part else { throw SessionError.noPlayableVersion }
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
        let player: any PlayerAdapter
        do {
            player = try makePlayer(engine)
            try await player.load(PlayerSource(source: source, sidecarSubtitles: sidecars), startAt: position)
        } catch let error as PlaybackError {
            throw SessionError.playback(error)
        }
        self.player = player
        self.engine = engine
        subtitleStreams = Self.offeredSubtitles(part, on: engine)
        if let audio { selectAudioTrack(audio, on: player) }
        selectedAudio = audio
        player.setSubtitleOffset(subtitleOffset)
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
    }

    // MARK: Tracks

    /// Switching to audio the current engine can't play (DTS while on AVPlayer) reopens the file
    /// in MPV at the same position.
    public func selectAudio(_ stream: MediaStream) async throws {
        guard let player, let engine else { return }
        if !EngineSelector.engine(engine, plays: stream) {
            Self.logger.info("Audio \(stream.codec ?? "?", privacy: .public) needs MPV; reopening")
            let position = player.currentTime
            let subtitle = selectedSubtitle.flatMap { SubtitlePolicy.isOffered($0, on: .mpv) ? $0 : nil }
            try await open(engine: .mpv, at: position, audio: stream, subtitle: subtitle, subtitleOffset: player.subtitleOffset)
            self.player?.play()
        } else {
            selectAudioTrack(stream, on: player)
            selectedAudio = stream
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

    private func selectAudioTrack(_ stream: MediaStream, on player: any PlayerAdapter) {
        guard let index = audioStreams.firstIndex(of: stream) else { return }
        let tracks = player.availableAudioTracks
        if tracks.indices.contains(index) { player.selectAudioTrack(tracks[index].id) }
    }

    private func selectSubtitleTrack(_ stream: MediaStream?, on player: any PlayerAdapter) async throws {
        guard let stream else {
            try await player.selectSubtitleTrack(nil)
            selectedSubtitle = nil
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
