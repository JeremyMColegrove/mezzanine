import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing
@testable import PlaybackKit

// MARK: Fakes

@MainActor
final class FakePlayer: PlayerAdapter {
    let engine: EngineChoice
    let events: AsyncStream<PlayerEvent>
    var state: PlayerState = .idle
    var currentTime: TimeInterval = 0
    var duration: TimeInterval? = 1_000
    var availableAudioTracks: [Track]
    var availableSubtitleTracks: [Track] = []
    var selectedAudioTrack: TrackID?
    var selectedSubtitleTrack: TrackID?
    var subtitleOffset: Double = 0
    var supportsAudioDelay: Bool { engine == .mpv }
    var drawsSubtitles: Bool { engine == .mpv }
    var currentSubtitle: SubtitleText?
    private(set) var loaded: (source: PlayerSource, startAt: TimeInterval)?
    /// Thrown by `load`, to test engine fallback.
    var loadError: PlaybackError?
    private(set) var calls: [String] = []
    private let embeddedSubtitles: Int

    init(engine: EngineChoice, audioTracks: Int = 3, embeddedSubtitles: Int = 2) {
        self.engine = engine
        events = AsyncStream { _ in }
        availableAudioTracks = (0..<audioTracks).map { Track(id: TrackID(rawValue: "a\($0)"), kind: .audio) }
        self.embeddedSubtitles = embeddedSubtitles
    }

    func load(_ source: PlayerSource, startAt: TimeInterval) async throws {
        if let loadError { throw loadError }
        loaded = (source, startAt)
        currentTime = startAt
        availableSubtitleTracks = (0..<embeddedSubtitles).map { Track(id: TrackID(rawValue: "s\($0)"), kind: .subtitle) }
            + source.sidecarSubtitles.filter { SubtitlePolicy.isOffered($0, on: engine) }
                .map { Track(id: $0.trackID, kind: .subtitle, isExternal: true) }
        state = .paused
    }
    func play() { calls.append("play"); state = .playing }
    func pause() { calls.append("pause"); state = .paused }
    func seek(to time: TimeInterval) async { calls.append("seek \(time)"); currentTime = time }
    func stop() { calls.append("stop"); state = .idle }
    func selectAudioTrack(_ id: TrackID?) { selectedAudioTrack = id }
    func selectSubtitleTrack(_ id: TrackID?) async throws { selectedSubtitleTrack = id }
    func setSubtitleOffset(_ seconds: Double) { subtitleOffset = seconds }
    func setAudioDelay(_ seconds: Double) {}
}

final class FakeServer: MediaServerBackend, @unchecked Sendable {
    let serverID = "server-1"
    private let lock = NSLock()
    private var _progress: [PlaybackProgress] = []
    var failProgress = false
    var progress: [PlaybackProgress] { lock.withLock { _progress } }

    func libraries() async throws -> [Library] { [] }
    func items(in library: Library, type: ItemType?, updatedSince: Date?) -> AsyncThrowingStream<[MediaItem], Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func itemCount(in library: Library, type: ItemType?) async throws -> Int { 0 }
    func item(_ id: ItemID) async throws -> MediaItemDetail { throw MediaError.notFound }
    func children(of id: ItemID) async throws -> [MediaItem] { [] }
    func imageURL(for image: ImageRef, width: Int, height: Int) -> URL? { nil }
    func playbackSource(for part: MediaPart) async throws -> PlaybackSource {
        PlaybackSource(url: URL(string: "https://server.test\(part.key)?token=t")!, playSessionID: "session-1")
    }
    func subtitleURL(for stream: MediaStream) -> URL? {
        stream.key.map { URL(string: "https://server.test\($0)?token=t")! }
    }
    func reportProgress(_ progress: PlaybackProgress) async throws {
        if failProgress { throw MediaError.serverUnreachable }
        lock.withLock { _progress.append(progress) }
    }
    func markWatched(_ id: ItemID, watched: Bool) async throws {}
}

// MARK: Test data

enum Episode {
    static func stream(_ id: String, _ kind: MediaStream.Kind, codec: String, language: String? = nil,
                       external: Bool = false, forced: Bool = false, configure: (inout MediaStream) -> Void = { _ in }) -> MediaStream {
        var stream = MediaStream(id: id, kind: kind)
        stream.codec = codec
        stream.languageTag = language
        stream.forced = forced
        if external { stream.key = "/library/streams/\(id)"; stream.format = codec }
        configure(&stream)
        return stream
    }

    /// An MP4 that AVPlayer plays: HEVC hvc1, English AAC + French EAC3 + DTS, two embedded mov_text,
    /// a sidecar SRT and a sidecar ASS (not offered on AVPlayer).
    static func detail(markers: [Marker] = [], resume: TimeInterval? = nil) -> MediaItemDetail {
        var part = MediaPart(id: "p1", key: "/library/parts/1/file.mp4")
        part.container = "mp4"
        part.streams = [
            stream("v", .video, codec: "hevc") { $0.codecTag = "hvc1"; $0.dynamicRange = .dolbyVision(profile: 8) },
            stream("a-en", .audio, codec: "aac", language: "en") { $0.selected = true },
            stream("a-fr", .audio, codec: "eac3", language: "fr"),
            stream("a-dts", .audio, codec: "dca", language: "en"),
            stream("s-en", .subtitle, codec: "mov_text", language: "en"),
            stream("s-fr", .subtitle, codec: "mov_text", language: "fr"),
            stream("pgs", .subtitle, codec: "pgs", language: "en"),
            stream("x-srt", .subtitle, codec: "srt", language: "de", external: true),
            stream("x-ass", .subtitle, codec: "ass", language: "ja", external: true),
        ]
        var version = MediaVersion(id: "m1")
        version.container = "mp4"
        version.parts = [part]
        var item = MediaItem(id: ItemID(serverID: "server-1", key: "100"), type: .episode, title: "Pilot")
        item.duration = 1_000
        item.resumePosition = resume
        item.media = [version]
        return MediaItemDetail(item: item, markers: markers)
    }

    static let next = MediaItem(id: ItemID(serverID: "server-1", key: "101"), type: .episode, title: "Episode 2")
    static let intro = Marker(kind: .intro, start: 30, end: 90, isFinal: false)
    static let credits = Marker(kind: .credits, start: 950, end: 1_000, isFinal: true)
}

// MARK: Tests

@MainActor
@Suite struct PlaybackSessionTests {
    final class Clock {
        var time: TimeInterval = 0
    }

    let server = FakeServer()
    let clock = Clock()
    private(set) var created: [FakePlayer] = []

    /// - Parameter failing: engines whose `load` throws that error.
    func session(failing: [EngineChoice: PlaybackError] = [:]) -> (PlaybackSession, () -> [FakePlayer]) {
        var players: [FakePlayer] = []
        let clock = clock
        let session = PlaybackSession(backend: server, now: { clock.time }) { engine in
            let player = FakePlayer(engine: engine)
            player.loadError = failing[engine]
            players.append(player)
            return player
        }
        return (session, { players })
    }

    func player(_ session: PlaybackSession) throws -> FakePlayer {
        try #require(session.player as? FakePlayer)
    }

    @Test func resumeRule() {
        var item = MediaItem(id: ItemID(serverID: "s", key: "1"), type: .movie, title: "M")
        item.duration = 1_000
        #expect(PlaybackSession.resumePosition(for: item) == 0)
        item.resumePosition = 3
        #expect(PlaybackSession.resumePosition(for: item) == 0, "the first seconds mean start over")
        item.resumePosition = 400
        #expect(PlaybackSession.resumePosition(for: item) == 400)
        item.resumePosition = 960
        #expect(PlaybackSession.resumePosition(for: item) == 0, "the last 5 % means finished")
    }

    @Test func startsAtTheResumePositionOnTheChosenEngine() async throws {
        let (session, players) = session()
        try await session.start(Episode.detail(resume: 400))
        let player = try player(session)
        #expect(players().map(\.engine) == [.avPlayer])
        #expect(player.loaded?.startAt == 400)
        #expect(player.loaded?.source.source.url.absoluteString == "https://server.test/library/parts/1/file.mp4?token=t")
        #expect(player.calls == ["play"])
        // Only the sidecars this engine can show are passed on as tracks; both are handed over.
        #expect(player.loaded?.source.sidecarSubtitles.map(\.id) == ["x-srt", "x-ass"])
        #expect(session.subtitleStreams.map(\.id) == ["s-en", "s-fr", "x-srt"], "PGS and ASS are not offered on AVPlayer")
        #expect(session.selectedAudio?.id == "a-en")
        #expect(player.selectedSubtitleTrack == nil, "subtitles off by default")
    }

    @Test func thePlanIsExposed() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail())
        let plan = try #require(session.plan)
        #expect(plan.engine == .avPlayer)
        #expect(plan.fallbacks == [.mpv])
        #expect(plan.audio?.streamID == "a-en")
        #expect(plan.video?.dolbyVision == .baseLayer, "the conservative environment assumes an SDR display")
    }

    /// An engine that can't open the file hands over to the plan's next engine, at the same position.
    @Test func failedOpenFallsBackToTheNextEngine() async throws {
        let (session, players) = session(failing: [.avPlayer: .cannotOpen("refused")])
        try await session.start(Episode.detail(resume: 400))
        #expect(players().map(\.engine) == [.avPlayer, .mpv])
        #expect(players()[0].calls == ["stop"], "the failed player is released")
        let mpv = try player(session)
        #expect(mpv.loaded?.startAt == 400)
        #expect(mpv.calls == ["play"])
        #expect(session.engine == .mpv)
        #expect(session.plan?.engine == .mpv)
        #expect(session.plan?.fallbacks == [])
        #expect(session.engineFailures.map(\.engine) == [.avPlayer], "the fallback is recorded for the stats overlay")
        #expect(session.engineFailures.first?.error == .cannotOpen("refused"))
        #expect(session.subtitleStreams.count == 5, "MPV's subtitles, not AVPlayer's")
    }

    @Test func networkFailuresDontTryAnotherEngine() async throws {
        let (session, players) = session(failing: [.avPlayer: .network("offline")])
        await #expect(throws: PlaybackSession.SessionError.playback(.network("offline"))) {
            try await session.start(Episode.detail())
        }
        #expect(players().map(\.engine) == [.avPlayer])
    }

    @Test func whenEveryEngineFailsTheLastErrorIsThrown() async throws {
        let (session, players) = session(failing: [.avPlayer: .unsupported("a"), .mpv: .engine("b")])
        await #expect(throws: PlaybackSession.SessionError.playback(.engine("b"))) {
            try await session.start(Episode.detail())
        }
        #expect(players().map(\.engine) == [.avPlayer, .mpv])
        #expect(session.player == nil)
    }

    @Test func explicitStartOverridesResume() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(resume: 400), startAt: 0)
        #expect(try player(session).loaded?.startAt == 0)
    }

    @Test func appliesRememberedTracks() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(), preferences: .init(audioLanguage: "fre", subtitleLanguage: "eng", subtitleOffset: -0.5))
        let player = try player(session)
        #expect(session.selectedAudio?.id == "a-fr")
        #expect(player.selectedAudioTrack == TrackID(rawValue: "a1"), "second audio stream → engine's second audio track")
        #expect(session.selectedSubtitle?.id == "s-en")
        #expect(player.selectedSubtitleTrack == TrackID(rawValue: "s0"))
        #expect(player.subtitleOffset == -0.5)
    }

    @Test func sidecarSubtitleMapsByStreamID() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(), preferences: .init(subtitleLanguage: "de"))
        #expect(try player(session).selectedSubtitleTrack == TrackID(rawValue: "sidecar-x-srt"))
    }

    @Test func rememberedTrackChoicesAreReported() async throws {
        let (session, _) = session()
        var choices: [PlaybackSession.TrackChoice] = []
        session.onTrackChoice = { choices.append($0) }
        try await session.start(Episode.detail())
        try await session.selectSubtitle(session.subtitleStreams[1])
        session.setSubtitleOffset(1.5)
        try await session.selectSubtitle(nil)
        #expect(choices.map(\.subtitleLanguage) == ["fr", "fr", nil])
        #expect(choices.map(\.subtitlesOn) == [true, true, false])
        #expect(choices.last?.subtitleOffset == 1.5)
    }

    /// DTS can't play in AVPlayer: choosing it reopens the file in MPV where it was.
    @Test func audioAVPlayerCantPlayReopensInMPV() async throws {
        let (session, players) = session()
        try await session.start(Episode.detail())
        try player(session).currentTime = 321
        try await session.selectAudio(try #require(session.audioStreams.first { $0.id == "a-dts" }))
        #expect(players().map(\.engine) == [.avPlayer, .mpv])
        #expect(players()[0].calls.last == "stop")
        let mpv = try player(session)
        #expect(mpv.loaded?.startAt == 321)
        #expect(mpv.selectedAudioTrack == TrackID(rawValue: "a2"))
        #expect(session.engine == .mpv)
        #expect(session.subtitleStreams.map(\.id) == ["s-en", "s-fr", "pgs", "x-srt", "x-ass"], "MPV offers every subtitle")
    }

    @Test func playableAudioSwitchesInPlace() async throws {
        let (session, players) = session()
        try await session.start(Episode.detail())
        try await session.selectAudio(session.audioStreams[1])
        #expect(players().count == 1)
        #expect(try player(session).selectedAudioTrack == TrackID(rawValue: "a1"))
    }

    // MARK: Timeline

    @Test func timelineCadenceAndEvents() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(resume: 100))
        let player = try player(session)

        await session.handle(.state(.playing))
        for second in stride(from: 101.0, through: 125, by: 1) {
            clock.time += 1
            player.currentTime = second
            await session.handle(.time(second))
        }
        player.state = .paused
        await session.handle(.state(.paused))
        await session.handle(.seeked(500))
        player.state = .playing
        await session.handle(.state(.playing))
        await session.handle(.state(.ended))

        let reports = server.progress.map { "\($0.state.rawValue)@\(Int($0.position))" }
        #expect(reports == ["playing@100", "playing@110", "playing@120", "paused@125", "paused@500", "playing@125", "stopped@1000"])
        #expect(server.progress.allSatisfy { $0.playSessionID == "session-1" && $0.duration == 1_000 && $0.item.key == "100" })
    }

    @Test func noReportsWhilePausedAndStopReportsTheEnd() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail())
        let player = try player(session)
        await session.handle(.state(.playing))
        player.state = .paused
        await session.handle(.state(.paused))
        clock.time += 60
        await session.handle(.time(0))
        player.currentTime = 42
        await session.stop()
        #expect(server.progress.map(\.state) == [.playing, .paused, .stopped])
        #expect(server.progress.last?.position == 42)
        #expect(player.calls.last == "stop")
        #expect(session.player == nil)
    }

    @Test func progressFailuresNeverInterruptPlayback() async throws {
        server.failProgress = true
        let (session, _) = session()
        try await session.start(Episode.detail())
        await session.handle(.state(.playing))
        #expect(try player(session).state == .playing)
    }

    // MARK: Prompts

    @Test func introSkipPrompt() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(markers: [Episode.intro]))
        await session.handle(.time(29))
        #expect(session.skipMarker == nil)
        await session.handle(.time(30))
        #expect(session.skipMarker == Episode.intro)
        await session.handle(.time(89.5))
        #expect(session.skipMarker == nil, "not offered in the last second")
        await session.handle(.time(45))
        await session.skip()
        #expect(try player(session).calls.last == "seek 90.0")
        #expect(session.skipMarker == nil)
    }

    @Test func finalCreditsOfferTheNextEpisodeInsteadOfSkipping() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(markers: [Episode.intro, Episode.credits]), next: Episode.next)
        await session.handle(.time(940))
        #expect(session.nextUp == nil)
        await session.handle(.time(951))
        #expect(session.nextUp == Episode.next)
        #expect(session.skipMarker == nil)
        session.dismissNextUp()
        await session.handle(.time(955))
        #expect(session.nextUp == nil, "stays dismissed")
    }

    @Test func creditsWithoutANextEpisodeCanBeSkipped() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(markers: [Episode.credits]))
        await session.handle(.time(951))
        #expect(session.skipMarker == Episode.credits)
        #expect(session.nextUp == nil)
    }

    @Test func withoutMarkersNextUpComesInTheLast30Seconds() async throws {
        let (session, _) = session()
        try await session.start(Episode.detail(), next: Episode.next)
        await session.handle(.time(960))
        #expect(session.nextUp == nil)
        await session.handle(.time(975))
        #expect(session.nextUp == Episode.next)
        await session.handle(.seeked(100))
        #expect(session.nextUp == nil, "seeking back withdraws it")
    }

    /// Real markers from the owner's server (canonical fixture).
    @Test func serverMarkers() async throws {
        let detail = try CanonicalFixtures.load(MediaItemDetail.self, "detail-episode-intro")
        let intro = try #require(detail.markers.first { $0.kind == .intro })
        let (session, _) = session()
        try await session.start(detail, startAt: 0)
        await session.handle(.time(intro.start + 1))
        #expect(session.skipMarker == intro)
    }

    @Test func noVersionIsAnError() async {
        let (session, _) = session()
        let empty = MediaItemDetail(item: MediaItem(id: ItemID(serverID: "s", key: "1"), type: .movie, title: "M"))
        await #expect(throws: PlaybackSession.SessionError.noPlayableVersion) { try await session.start(empty) }
    }
}
