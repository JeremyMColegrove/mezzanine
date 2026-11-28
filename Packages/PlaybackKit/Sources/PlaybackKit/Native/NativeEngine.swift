import AVFoundation
import CoreMedia
import Foundation
import MediaCore
import os

/// The native engine behind `PlayerAdapter`: FFmpeg reads any container (MKV, MP4…), Apple's
/// renderers decode and present the picture (VideoToolbox, the system's HDR and Dolby Vision path)
/// and play the sound, on one clock (`AVSampleBufferRenderSynchronizer`). docs/native-engine-plan.md.
///
/// Built so far: H.264/HEVC/AV1 video with Dolby Vision profiles 5 and 8 as-is; AC3/EAC3 handed to
/// the system compressed (bitstreamed to a receiver, Atmos intact) and other audio decoded to PCM
/// with its channel layout; audio track switches and delay changes without interrupting the video;
/// embedded text subtitles and SRT/WebVTT sidecars drawn by the app (`currentSubtitle`). Not yet:
/// profile 7 conversion, bitmap subtitles, Annex B streams (MPEG-TS); plans don't ask for them
/// (`NativeFeature`), and a plan that does gets `.unsupported`.
@MainActor
public final class NativeEngine: PlayerAdapter {
    public let engine = EngineChoice.native
    public let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    /// For the player view. Add it to the view hierarchy before `load`, or call `redisplay()` once
    /// it is in a window: frames enqueued outside a window are never displayed.
    public let displayLayer = AVSampleBufferDisplayLayer()
    let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let sidecarLoader: SidecarLoader
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Native")

    public private(set) var state: PlayerState = .idle { didSet { if state != oldValue { continuation.yield(.state(state)) } } }
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval?
    public private(set) var availableAudioTracks: [Track] = []
    public private(set) var availableSubtitleTracks: [Track] = []
    public private(set) var selectedAudioTrack: TrackID?
    public private(set) var selectedSubtitleTrack: TrackID?
    public private(set) var subtitleOffset: Double = 0
    public private(set) var audioDelay: Double = 0
    public private(set) var currentSubtitle: SubtitleText? {
        didSet { if currentSubtitle != oldValue { continuation.yield(.subtitle(currentSubtitle)) } }
    }
    public let drawsSubtitles = false
    public let supportsAudioDelay = true
    /// What the file turned out to be (for the stats overlay and the confirmed plan).
    public private(set) var openInfo: OpenInfo?
    /// Codecs handed to the system compressed for this file (the plan's `compressedAudio`).
    private var compressedCodecs: Set<String> = []
    /// The selected audio goes to the system compressed (passthrough where the output takes it).
    public var audioIsCompressed: Bool {
        selectedAudioTrack.flatMap { id in availableAudioTracks.first { $0.id == id }?.codec }.map(compressedCodecs.contains) ?? false
    }

    public struct OpenInfo: Sendable, Equatable {
        public let videoCodec: String?
        public let isDolbyVision: Bool
    }

    private var pipeline: NativePipeline?
    private var tickTask: Task<Void, Never>?
    private var wantsPlay = false
    private var audioStreams: [TrackID: Int32] = [:]
    private var embeddedSubtitles: [TrackID: Int32] = [:]
    private var sidecars: [TrackID: SidecarSubtitle] = [:]
    private var activeEmbedded: (stream: Int32, version: Int, timeline: SubtitleTimeline)?
    private var activeSidecar: SubtitleTimeline?
    private var openWaiter: ResumeOnce<NativePipeline.OpenInfo>?
    private var prerollWaiters: [(generation: Int, once: ResumeOnce<Void>)] = []
    private var lastReportedTime: TimeInterval = -1
    /// Bumped by every `stop` (so every `load`): events from an earlier pipeline are dropped.
    private var loadID = 0
    /// Bumped by every subtitle selection: a sidecar that finishes downloading after a newer
    /// selection is dropped.
    private var subtitleSelection = 0

    /// - Parameter muted: tests play without sound.
    public init(muted: Bool = false, session: URLSession = .shared) {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        sidecarLoader = SidecarLoader(session: session)
        audioRenderer.isMuted = muted
        synchronizer.addRenderer(displayLayer.sampleBufferRenderer)
        synchronizer.addRenderer(audioRenderer)
        displayLayer.videoGravity = .resizeAspect
    }

    isolated deinit {
        tickTask?.cancel()
        pipeline?.stop()
        continuation.finish()
    }

    // MARK: Loading

    public func load(_ source: PlayerSource, startAt: TimeInterval) async throws {
        stop()
        state = .loading
        PlaybackAudioSession.activate()
        compressedCodecs = Set((source.plan?.compressedAudio ?? [.ac3, .eac3]).map(\.rawValue))
        let load = loadID
        let pipeline = NativePipeline(videoRenderer: displayLayer.sampleBufferRenderer, audioRenderer: audioRenderer,
                                      plan: source.plan) { [weak self] event in
            Task { @MainActor in
                guard let self, self.loadID == load else { return }
                self.handle(event)
            }
        }
        self.pipeline = pipeline
        let info: NativePipeline.OpenInfo
        do {
            info = try await ResumeOnce<NativePipeline.OpenInfo>.wait(timeout: Timeouts.load + .seconds(5),
                                                                       timeoutError: .cannotOpen("timed out opening the file")) { once in
                openWaiter = once
                pipeline.start(url: source.source.url, headers: source.source.headers) { info in Self.defaultAudio(info) }
            }
        } catch {
            openWaiter = nil
            guard self.pipeline === pipeline else { throw PlaybackError.engine("replaced while loading") }
            // Timed out (or failed): the demux thread may still be opening; don't let it go on
            // reading and feeding the renderers of an engine that reported failure.
            pipeline.stop()
            self.pipeline = nil
            loadID += 1
            throw fail(error as? PlaybackError ?? .cannotOpen(error.localizedDescription))
        }
        openWaiter = nil
        guard self.pipeline === pipeline else { throw PlaybackError.engine("replaced while loading") }

        duration = info.duration
        if let duration { continuation.yield(.duration(duration)) }
        openInfo = OpenInfo(videoCodec: info.videoCodec, isDolbyVision: info.isDolbyVision)
        buildTracks(info, sidecars: source.sidecarSubtitles)
        continuation.yield(.tracksChanged)
        startTicking()
        await reposition(to: startAt)
        guard self.pipeline === pipeline else { throw PlaybackError.engine("replaced while loading") }
        if case .failed(let error) = state { throw error }
        state = .paused
    }

    /// The audio stream to start with: the file's default, else the first. The session then selects
    /// the plan's track by position (backend stream IDs aren't the file's stream indexes).
    nonisolated static func defaultAudio(_ info: NativePipeline.OpenInfo) -> Int32? {
        let audio = info.streams.filter { $0.kind == .audio }
        return (audio.first(where: \.isDefault) ?? audio.first)?.index
    }

    private func buildTracks(_ info: NativePipeline.OpenInfo, sidecars sources: [SidecarSubtitle]) {
        audioStreams = [:]
        embeddedSubtitles = [:]
        sidecars = [:]
        let audio = info.streams.filter { $0.kind == .audio }
        let initial = Self.defaultAudio(info)
        availableAudioTracks = audio.map { stream in
            let id = TrackID(rawValue: "audio-\(stream.index)")
            audioStreams[id] = stream.index
            return Track(id: id, kind: .audio, language: stream.language, title: stream.title, codec: stream.codecName,
                         isDefault: stream.isDefault)
        }
        selectedAudioTrack = audioStreams.first { $0.value == initial }?.key
        var subtitles: [Track] = info.streams.filter { $0.kind == .subtitle && TextSubtitleDecoder.codecs.contains($0.codecID) }.map { stream in
            let id = TrackID(rawValue: "embedded-\(stream.index)")
            embeddedSubtitles[id] = stream.index
            return Track(id: id, kind: .subtitle, language: stream.language, title: stream.title, codec: stream.codecName,
                         isDefault: stream.isDefault)
        }
        for sidecar in sources where SubtitlePolicy.isOffered(sidecar, on: .native) {
            sidecars[sidecar.trackID] = sidecar
            subtitles.append(Track(id: sidecar.trackID, kind: .subtitle, language: sidecar.language, title: sidecar.title,
                                   codec: sidecar.format, isExternal: true))
        }
        availableSubtitleTracks = subtitles
    }

    private func handle(_ event: NativePipeline.Event) {
        switch event {
        case let .opened(info):
            openWaiter?.resume(returning: info)
        case let .openFailed(error):
            openWaiter?.resume(throwing: error)
        case let .prerolled(generation):
            let ready = prerollWaiters.filter { $0.generation <= generation }
            prerollWaiters.removeAll { $0.generation <= generation }
            ready.forEach { $0.once.resume() }
        case let .failed(error):
            guard pipeline != nil else { return }
            _ = fail(error)
        }
    }

    private func fail(_ error: PlaybackError) -> PlaybackError {
        Self.logger.error("Playback failed: \(String(describing: error), privacy: .public)")
        wantsPlay = false
        synchronizer.rate = 0
        state = .failed(error)
        return error
    }

    // MARK: Transport

    public func play() {
        guard pipeline != nil else { return }
        if case .failed = state { return }
        if state == .ended {
            Task {
                await seek(to: 0)
                play()
            }
            return
        }
        wantsPlay = true
        synchronizer.rate = 1
        state = .playing
    }

    public func pause() {
        guard pipeline != nil else { return }
        wantsPlay = false
        synchronizer.rate = 0
        if state == .playing || state == .buffering { state = .paused }
    }

    public func seek(to time: TimeInterval) async {
        guard pipeline != nil else { return }
        await reposition(to: time)
        if state == .ended { state = .paused }
        continuation.yield(.seeked(currentTime))
    }

    /// Moves the clock and the file to `time` and waits (bounded) until the frame there is with the
    /// renderer; playing resumes if it was playing.
    private func reposition(to time: TimeInterval) async {
        guard let pipeline else { return }
        let target = min(max(0, time), duration.map { max(0, $0 - 0.001) } ?? .greatestFiniteMagnitude)
        synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 90_000))
        currentTime = target
        let generation = pipeline.requestSeek(to: target)
        try? await ResumeOnce<Void>.wait(timeout: Timeouts.seek, timeoutError: .engine("seek timed out")) { once in
            prerollWaiters.append((generation, once))
        }
        guard self.pipeline === pipeline else { return }
        // A timed-out wait is still listed; its preroll will never matter now.
        prerollWaiters.removeAll { $0.generation == generation }
        if wantsPlay {
            synchronizer.setRate(1, time: CMTime(seconds: target, preferredTimescale: 90_000))
        }
        updateSubtitle()
    }

    /// Re-sends the picture from the current position. Call it when `displayLayer` moves into a
    /// window (or another one): frames handed over while it was outside a window are never shown.
    public var videoLayer: CALayer? { displayLayer }

    public func videoLayerDidMoveToWindow() async { await redisplay() }

    public func redisplay() async {
        guard pipeline != nil else { return }
        await reposition(to: currentTime)
    }

    public func stop() {
        loadID += 1
        subtitleSelection += 1
        tickTask?.cancel()
        tickTask = nil
        pipeline?.stop()
        pipeline = nil
        openWaiter?.resume(throwing: PlaybackError.engine("stopped"))
        openWaiter = nil
        prerollWaiters.forEach { $0.once.resume() }
        prerollWaiters = []
        wantsPlay = false
        synchronizer.setRate(0, time: .zero)
        sidecarLoader.removeAll()
        audioStreams = [:]
        embeddedSubtitles = [:]
        sidecars = [:]
        activeEmbedded = nil
        activeSidecar = nil
        availableAudioTracks = []
        availableSubtitleTracks = []
        selectedAudioTrack = nil
        selectedSubtitleTrack = nil
        currentSubtitle = nil
        openInfo = nil
        currentTime = 0
        duration = nil
        lastReportedTime = -1
        state = .idle
    }

    /// For tests: the pipeline's buffering state.
    var pipelineStatus: NativePipeline.Status? { pipeline?.status() }

    // MARK: Clock

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard let pipeline else { return }
        let time = synchronizer.currentTime().seconds
        if time.isFinite { currentTime = max(0, time) }
        if case .failed = state { return }
        let status = pipeline.status()
        if let failure = status.failure {
            _ = fail(failure)
            return
        }
        if displayLayer.sampleBufferRenderer.status == .failed {
            let message = displayLayer.sampleBufferRenderer.error?.localizedDescription ?? "the video can't be decoded"
            _ = fail(.engine(message))
            return
        }

        if wantsPlay {
            let end = status.endTime > 0 ? status.endTime : duration ?? .greatestFiniteMagnitude
            if status.endOfFile, currentTime >= end - 0.05 {
                wantsPlay = false
                synchronizer.rate = 0
                currentTime = min(end, duration ?? end)
                state = .ended
            } else if state == .playing, !status.endOfFile, status.bufferedUntil - currentTime < 0.1 {
                synchronizer.setRate(0, time: CMTime(seconds: currentTime, preferredTimescale: 90_000))
                state = .buffering
            } else if state == .buffering, status.endOfFile || status.bufferedUntil - currentTime >= 1.5 {
                synchronizer.setRate(1, time: CMTime(seconds: currentTime, preferredTimescale: 90_000))
                state = .playing
            }
        }
        if abs(currentTime - lastReportedTime) >= 0.09 {
            lastReportedTime = currentTime
            continuation.yield(.time(currentTime))
        }
        updateSubtitle()
    }

    // MARK: Tracks

    public func selectAudioTrack(_ id: TrackID?) {
        guard let pipeline, id != selectedAudioTrack else { return }
        let index = id.flatMap { audioStreams[$0] }
        selectedAudioTrack = index == nil ? nil : id
        pipeline.restartAudio(index, delay: audioDelay, at: audioRestartTime)
    }

    /// Where restarted audio begins: a little ahead while playing, so it arrives before it's due
    /// (the video keeps playing meanwhile); right here while paused.
    private var audioRestartTime: TimeInterval {
        state == .playing || state == .buffering ? currentTime + Self.audioRestartLead : currentTime
    }

    static let audioRestartLead: TimeInterval = 0.4

    public func selectSubtitleTrack(_ id: TrackID?) async throws {
        guard let pipeline else { return }
        subtitleSelection += 1
        let selection = subtitleSelection
        activeEmbedded = nil
        activeSidecar = nil
        selectedSubtitleTrack = nil
        currentSubtitle = nil
        guard let id else { return }
        if let stream = embeddedSubtitles[id] {
            activeEmbedded = (stream, pipeline.cues.version(of: stream), pipeline.cues.timeline(for: stream))
        } else if let sidecar = sidecars[id] {
            let timeline = try await sidecarLoader.timeline(for: sidecar)
            // Another selection (or another file) came while it downloaded: that one stands.
            guard selection == subtitleSelection, self.pipeline === pipeline else { return }
            activeSidecar = timeline
        } else {
            return
        }
        selectedSubtitleTrack = id
        updateSubtitle()
    }

    public func setSubtitleOffset(_ seconds: Double) {
        subtitleOffset = seconds
        updateSubtitle()
    }

    public func setAudioDelay(_ seconds: Double) {
        guard seconds != audioDelay else { return }
        audioDelay = seconds
        guard let pipeline else { return }
        pipeline.restartAudio(selectedAudioTrack.flatMap { audioStreams[$0] }, delay: seconds, at: audioRestartTime)
    }

    private func updateSubtitle() {
        if let pipeline, let active = activeEmbedded {
            let version = pipeline.cues.version(of: active.stream)
            if version != active.version {
                activeEmbedded = (active.stream, version, pipeline.cues.timeline(for: active.stream))
            }
            currentSubtitle = activeEmbedded?.timeline.text(at: currentTime, offset: subtitleOffset)
        } else if let activeSidecar {
            currentSubtitle = activeSidecar.text(at: currentTime, offset: subtitleOffset)
        } else {
            currentSubtitle = nil
        }
    }
}
