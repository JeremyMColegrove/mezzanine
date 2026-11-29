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
    #if os(tvOS)
    public private(set) var displayCriteria: AVDisplayCriteria?
    #endif
    /// Codecs handed to the system compressed for this file (the plan's `compressedAudio`).
    private var compressedCodecs: Set<String> = []
    /// The selected audio goes to the system compressed (passthrough where the output takes it).
    public var audioIsCompressed: Bool {
        selectedAudioTrack.flatMap { id in availableAudioTracks.first { $0.id == id }?.codec }.map(compressedCodecs.contains) ?? false
    }

    public struct OpenInfo: Sendable, Equatable {
        public let videoCodec: String?
        public let isDolbyVision: Bool
        /// Profile 7 shown as 8.1 (enhancement layer dropped, RPUs converted).
        public let convertsProfile7: Bool
        /// Why the plan's Dolby Vision plays as its HDR10 base layer instead; nil: it doesn't.
        public var dolbyVisionLoss: String? = nil
    }

    private var pipeline: NativePipeline?
    private var tickTask: Task<Void, Never>?
    private var wantsPlay = false
    private var audioStreams: [TrackID: Int32] = [:]
    private var embeddedSubtitles: [TrackID: Int32] = [:]
    private var sidecars: [TrackID: SidecarSubtitle] = [:]
    private var activeEmbedded: (stream: Int32, version: Int, timeline: SubtitleTimeline)?
    private var activeSidecar: SubtitleTimeline?
    /// The selected subtitle is styled ASS, drawn by libass (`pipeline.ass`).
    private var activeASS: ASSSubtitles.Key?
    /// The picture's size on screen in pixels (`setSubtitleCanvasSize`); else the video's own size.
    private var subtitleCanvas: CGSize?
    private var videoSize: CGSize?
    /// libass renders here, never on the main actor (a busy typeset sign takes milliseconds).
    private let assQueue = DispatchQueue(label: "Streamarr.native.ass", qos: .userInteractive)
    private var assRendering = false
    /// A render was asked for while one ran: one more follows, at the latest time.
    private var assPending = false
    /// The next render draws even if libass sees no change (a new selection shows at once).
    private var assForce = false
    private var openWaiter: ResumeOnce<NativePipeline.OpenInfo>?
    private var prerollWaiters: [(generation: Int, once: ResumeOnce<Void>)] = []
    private var lastReportedTime: TimeInterval = -1
    /// Bumped by every `stop` (so every `load`): events from an earlier pipeline are dropped.
    private var loadID = 0
    /// Bumped by every subtitle selection: a sidecar that finishes downloading after a newer
    /// selection is dropped.
    private var subtitleSelection = 0

    /// Debug diagnostics: what playback did, second by second (`engineLog`).
    private var trace = PlaybackTrace()
    private var lastTick: ContinuousClock.Instant?
    private var lastTraceLine: (at: ContinuousClock.Instant, counters: NativePipeline.TraceCounters)?
    /// The clock at the previous tick while playing, to spot it stalling or jumping against the wall clock.
    private var lastClockSample: (at: ContinuousClock.Instant, time: TimeInterval)?
    /// Over the current trace second: the clock's worst lag and lead against the wall clock between ticks.
    private var clockWorst: (behind: TimeInterval, ahead: TimeInterval) = (0, 0)
    /// The renderer's own counters at the previous trace line (frames shown, dropped, delayed).
    private var lastRendererMetrics: (total: Int, dropped: Int, corrupted: Int, optimized: Int, delay: TimeInterval)?
    private var rendererObservers: [NSObjectProtocol] = []
    /// `videoLayerDidMoveToWindow` was called: frames sent from now on are shown.
    private var layerInWindow = false
    /// Frames went to the renderer before the layer was in a window: showing the picture needs a re-seek.
    private var framesSentOutsideWindow = false
    public var engineLog: [String] { trace.lines }

    /// ASS/SSA is styled by libass (pictures in `SubtitleText.images`); off where the app draws
    /// only text, and ASS then shows as plain text.
    private let styledASS: Bool

    /// - Parameters:
    ///   - muted: tests play without sound.
    ///   - styledASS: render ASS/SSA with libass (the app must draw subtitle pictures).
    public init(muted: Bool = false, session: URLSession = .shared, styledASS: Bool = true) {
        self.styledASS = styledASS
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        sidecarLoader = SidecarLoader(session: session)
        audioRenderer.isMuted = muted
        synchronizer.addRenderer(displayLayer.sampleBufferRenderer)
        synchronizer.addRenderer(audioRenderer)
        displayLayer.videoGravity = .resizeAspect
        observeRenderers()
    }

    isolated deinit {
        rendererObservers.forEach(NotificationCenter.default.removeObserver)
        tickTask?.cancel()
        pipeline?.stop()
        continuation.finish()
    }

    // MARK: Loading

    public func load(_ source: PlayerSource, startAt: TimeInterval) async throws {
        stop()
        state = .loading
        let load = loadID
        await PlaybackAudioSession.activate()
        guard loadID == load else { throw CancellationError() }   // replaced while loading: not an engine failure
        compressedCodecs = Set((source.plan?.compressedAudio ?? [.ac3, .eac3]).map(\.rawValue))
        trace.removeAll()
        lastTraceLine = nil
        lastClockSample = nil
        lastRendererMetrics = nil
        let pipeline = NativePipeline(videoRenderer: displayLayer.sampleBufferRenderer, audioRenderer: audioRenderer,
                                      plan: source.plan, clock: NativePipeline.Clock(synchronizer: synchronizer),
                                      cacheURL: source.source.url, headers: source.source.headers,
                                      styledASS: styledASS) { [weak self] event in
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
            guard self.pipeline === pipeline else { throw CancellationError() }   // replaced while loading: not an engine failure
            // Timed out (or failed): the demux thread may still be opening; don't let it go on
            // reading and feeding the renderers of an engine that reported failure.
            pipeline.stop()
            self.pipeline = nil
            loadID += 1
            throw fail(error as? PlaybackError ?? .cannotOpen(error.localizedDescription))
        }
        openWaiter = nil
        guard self.pipeline === pipeline else { throw CancellationError() }   // replaced while loading: not an engine failure

        duration = info.duration
        if let duration { continuation.yield(.duration(duration)) }
        openInfo = OpenInfo(videoCodec: info.videoCodec, isDolbyVision: info.isDolbyVision, convertsProfile7: info.convertsProfile7,
                            dolbyVisionLoss: info.dolbyVisionLoss)
        #if os(tvOS)
        displayCriteria = DisplayCriteriaRequest.make(source.plan?.display, format: info.videoFormat?.description, frameRate: info.frameRate)
        #endif
        videoSize = info.videoFormat.map { format in
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.description)
            return CGSize(width: Int(dimensions.width), height: Int(dimensions.height))
        }
        buildTracks(info, sidecars: source.sidecarSubtitles)
        continuation.yield(.tracksChanged)
        traceOpened(info)
        startTicking()
        await reposition(to: startAt)
        // The layer reached its window while the first frame was on its way: send it again.
        if layerInWindow, framesSentOutsideWindow, self.pipeline === pipeline {
            framesSentOutsideWindow = false
            trace.log(at: currentTime, "video layer reached its window during loading: re-sending the picture")
            await reposition(to: startAt)
        }
        guard self.pipeline === pipeline else { throw CancellationError() }   // replaced while loading: not an engine failure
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
        let drawable = TextSubtitleDecoder.codecs.union(BitmapSubtitleDecoder.codecs)
        var subtitles: [Track] = info.streams.filter { $0.kind == .subtitle && drawable.contains($0.codecID) }.map { stream in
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
        synchronizer.rate = playRate
        state = .playing
        trace.log(at: currentTime, "play")
    }

    /// 1, or a catch-up rate during a quality handover (`setCatchUpRate`).
    private var playRate: Float = 1

    public var preciseTime: TimeInterval {
        let time = synchronizer.currentTime().seconds
        return pipeline != nil && time.isFinite ? max(0, time) : currentTime
    }

    public func setHandoverMuted(_ muted: Bool) {
        audioRenderer.volume = muted ? 0 : 1
    }

    /// Not with compressed audio: passthrough can't play at another rate. Going back to 1 works in
    /// any state, so a stream paused mid-catch-up doesn't resume at the catch-up rate.
    public func setCatchUpRate(_ rate: Double) -> Bool {
        guard pipeline != nil else { return false }
        if rate == 1 {
            playRate = 1
            if state == .playing { synchronizer.rate = 1 }
            return true
        }
        guard state == .playing, !audioIsCompressed else { return false }
        playRate = Float(rate)
        synchronizer.rate = playRate
        return true
    }

    public func pause() {
        guard pipeline != nil else { return }
        wantsPlay = false
        synchronizer.rate = 0
        // Exactly where the clock stopped, not the last tick.
        let stopped = synchronizer.currentTime().seconds
        if stopped.isFinite { currentTime = max(0, stopped) }
        if state == .playing || state == .buffering { state = .paused }
        trace.log(at: currentTime, "pause")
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
        if !layerInWindow { framesSentOutsideWindow = true }
        let target = min(max(0, time), duration.map { max(0, $0 - 0.001) } ?? .greatestFiniteMagnitude)
        synchronizer.setRate(0, time: CMTime(seconds: target, preferredTimescale: 90_000))
        trace.log(at: currentTime, String(format: "seek to %.3f", target))
        currentTime = target
        let generation = pipeline.requestSeek(to: target)
        try? await ResumeOnce<Void>.wait(timeout: Timeouts.seek, timeoutError: .engine("seek timed out")) { once in
            prerollWaiters.append((generation, once))
        }
        guard self.pipeline === pipeline else { return }
        // A timed-out wait is still listed; its preroll will never matter now.
        prerollWaiters.removeAll { $0.generation == generation }
        if wantsPlay {
            // Playing resumes once enough is buffered (`tick`), not with only the first frame in:
            // the clock would run ahead of a near-empty queue.
            let status = pipeline.status()
            if status.endOfFile || status.bufferedUntil - target >= Self.resumeAhead {
                synchronizer.setRate(playRate, time: CMTime(seconds: target, preferredTimescale: 90_000))
                if state == .buffering { state = .playing }
            } else {
                state = .buffering
            }
        }
        updateSubtitle()
    }

    /// Re-sends the picture from the current position. Call it when `displayLayer` moves into a
    /// window (or another one): frames handed over while it was outside a window are never shown.
    public var videoLayer: CALayer? { displayLayer }

    /// Re-sends the picture only when frames went out before the layer was in a window. A re-seek
    /// throws away the buffer (re-read over the network), so it's skipped when nothing was missed.
    public func videoLayerDidMoveToWindow() async {
        layerInWindow = true
        guard framesSentOutsideWindow else { return }
        guard state != .loading else { return }   // `load` re-shows the picture when it finishes.
        framesSentOutsideWindow = false
        trace.log(at: currentTime, "video layer moved to a window: re-sending the picture")
        await redisplay()
    }

    public func redisplay() async {
        guard pipeline != nil else { return }
        await reposition(to: currentTime)
    }

    public func stop() {
        loadID += 1
        #if os(tvOS)
        displayCriteria = nil
        #endif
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
        framesSentOutsideWindow = false
        synchronizer.setRate(0, time: .zero)
        playRate = 1
        audioRenderer.volume = 1
        sidecarLoader.removeAll()
        audioStreams = [:]
        embeddedSubtitles = [:]
        sidecars = [:]
        activeEmbedded = nil
        activeSidecar = nil
        activeASS = nil
        videoSize = nil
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

    public func holdReadAhead(_ held: Bool) {
        pipeline?.cache?.setHeld(held)
    }

    /// The read-ahead cache's measured download speed.
    public var networkSpeed: Double? { pipeline?.cache?.downloadSpeed }

    /// Demuxed plus downloaded-but-not-demuxed, ahead of the clock.
    public var bufferedAhead: TimeInterval? {
        guard let pipeline else { return nil }
        let status = pipeline.status()
        if status.endOfFile || pipeline.cache?.reachedEnd == true { return .infinity }
        let demuxed = max(0, status.bufferedUntil - currentTime)
        guard pipeline.cache != nil else { return demuxed }
        return pipeline.cachedAhead().map { demuxed + $0 }
    }

    public var diagnostics: [(label: String, value: String)] {
        guard let openInfo else { return [] }
        var rows: [(label: String, value: String)] = []
        if let speed = networkSpeed { rows.append(("Network", String(format: "%.1f Mbps", speed / 1_000_000))) }
        if let ahead = bufferedAhead {
            rows.append(("Buffered", ahead.isInfinite ? "to the end" : String(format: "%.0f s ahead", ahead)
                         + (pipeline?.cache?.isFull == true ? " (full)" : "")))
        }
        if openInfo.convertsProfile7 {
            rows.append(("Dolby Vision", "profile 7 → 8.1 (enhancement layer dropped)"))
        } else if openInfo.isDolbyVision {
            rows.append(("Dolby Vision", "system decoder"))
        } else if let loss = openInfo.dolbyVisionLoss {
            // The display criteria follow the real format description, so the TV gets the base layer's HDR10 too.
            rows.append(("Actual Output", "HDR10 base layer, not Dolby Vision: \(loss)"))
        }
        if let status = pipeline?.status() {
            if status.failedRPUs > 0 { rows.append(("RPUs dropped", "\(status.failedRPUs)")) }
            let trace = status.trace
            rows.append(("Late Frames", "\(trace.videoLate) of \(trace.videoEnqueued)"
                         + (trace.videoLate > 0 ? String(format: " (worst %.0f ms)", trace.worstLateness * 1000) : "")))
            rows.append(("Queued", String(format: "video %.1f s, audio %.1f s", trace.videoQueued, trace.audioQueued)))
        }
        return rows
    }

    // MARK: Trace

    private func traceOpened(_ info: NativePipeline.OpenInfo) {
        let size = info.videoFormat.map { box -> String in
            let dimensions = CMVideoFormatDescriptionGetDimensions(box.description)
            return "\(dimensions.width)×\(dimensions.height)"
        } ?? "no video"
        let rate = info.frameRate.map { String(format: "%.3f fps", $0) } ?? "frame rate unknown"
        let audio = selectedAudioTrack.flatMap { id in availableAudioTracks.first { $0.id == id } }
        trace.log(at: currentTime, "opened: \(info.videoCodec ?? "?") \(size) \(rate), Dolby Vision \(info.isDolbyVision)"
                  + ", audio \(audio?.codec ?? "none")\(audioIsCompressed ? " (compressed)" : "")")
    }

    /// Once a second while playing: the buffer, frames handed over late, and the network.
    private func traceSecond(_ counters: NativePipeline.TraceCounters, now: ContinuousClock.Instant) {
        guard state == .playing || state == .buffering else {
            lastTraceLine = nil
            return
        }
        guard let last = lastTraceLine else {
            lastTraceLine = (now, counters)
            return
        }
        let elapsed = (now - last.at) / .seconds(1)
        guard elapsed >= 1 else { return }
        lastTraceLine = (now, counters)
        let frames = counters.videoEnqueued - last.counters.videoEnqueued
        let late = counters.videoLate - last.counters.videoLate
        let failures = counters.videoDecodeFailures - last.counters.videoDecodeFailures
        let megabits = Double(counters.bytesRead - last.counters.bytesRead) * 8 / elapsed / 1_000_000
        let clock = String(format: "clock vs wall -%.0f/+%.0f ms", clockWorst.behind * 1000, clockWorst.ahead * 1000)
        clockWorst = (0, 0)
        trace.log(at: currentTime, String(format: "%@ | queued video %.1f s, audio %.1f s | %d frames to renderer in %.2f s, %d late%@ | %@ | read %.1f Mbps",
                                          state == .playing ? "playing" : "buffering", counters.videoQueued, counters.audioQueued,
                                          frames, elapsed, late,
                                          (late > 0 ? String(format: " (worst so far %.0f ms)", counters.worstLateness * 1000) : "")
                                              + (failures > 0 ? ", \(failures) DECODE FAILURES" : ""),
                                          clock, megabits))
        traceRendererMetrics()
    }

    /// What the video renderer itself did since the last line: frames it showed, dropped (decoded too
    /// late to show) or found corrupt, and how late it showed them in total. Logged as its own line.
    private func traceRendererMetrics() {
        let load = loadID
        displayLayer.sampleBufferRenderer.loadVideoPerformanceMetrics { [weak self] metrics in
            guard let metrics else { return }
            let now = (total: metrics.totalNumberOfFrames, dropped: metrics.numberOfDroppedFrames,
                       corrupted: metrics.numberOfCorruptedFrames,
                       optimized: metrics.numberOfFramesDisplayedUsingOptimizedCompositing, delay: metrics.totalAccumulatedFrameDelay)
            Task { @MainActor in
                guard let self, self.loadID == load else { return }
                defer { self.lastRendererMetrics = now }
                guard let last = self.lastRendererMetrics else { return }
                let dropped = now.dropped - last.dropped
                let corrupted = now.corrupted - last.corrupted
                let flag = dropped > 0 || corrupted > 0 ? "RENDERER DROPPED" : "renderer"
                self.trace.log(at: self.currentTime, String(format: "%@: %d frames, %d dropped, %d corrupt, %d direct to display, frame delay %.0f ms",
                                                            flag, now.total - last.total, dropped, corrupted, now.optimized - last.optimized,
                                                            (now.delay - last.delay) * 1000))
            }
        }
    }

    /// Each tick while playing: how far the clock moved against the wall clock. A stall or jump of
    /// the clock (the audio output's clock drives it) shows as stutter with every frame on time.
    private func sampleClock(_ time: TimeInterval, now: ContinuousClock.Instant) {
        guard state == .playing, synchronizer.rate == 1, time.isFinite else {
            lastClockSample = nil
            return
        }
        defer { lastClockSample = (now, time) }
        guard let last = lastClockSample else { return }
        let wall = (now - last.at) / .seconds(1)
        let deviation = (time - last.time) - wall
        if deviation < 0 { clockWorst.behind = max(clockWorst.behind, -deviation) } else { clockWorst.ahead = max(clockWorst.ahead, deviation) }
        if abs(deviation) > 0.03 {
            trace.log(at: time, String(format: "CLOCK %@ %.0f ms in %.0f ms of wall time", deviation < 0 ? "STALLED" : "JUMPED",
                                       abs(deviation) * 1000, wall * 1000))
        }
    }

    private func observeRenderers() {
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: AnyObject, _ message: String) {
            rendererObservers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.trace.log(at: self?.currentTime ?? 0, message) }
            })
        }
        observe(.AVSampleBufferAudioRendererWasFlushedAutomatically, audioRenderer,
                "AUDIO RENDERER FLUSHED by the system (output changed or interrupted)")
        observe(.AVSampleBufferAudioRendererOutputConfigurationDidChange, audioRenderer, "audio output configuration changed")
        observe(AVSampleBufferVideoRenderer.requiresFlushToResumeDecodingDidChangeNotification, displayLayer.sampleBufferRenderer,
                "VIDEO RENDERER needs a flush to resume decoding")
        observe(AVSampleBufferRenderSynchronizer.rateDidChangeNotification, synchronizer, "clock rate changed")
    }

    private static func milliseconds(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }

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
        let now = ContinuousClock.now
        if let lastTick, now - lastTick > .milliseconds(150) {
            trace.log(at: currentTime, "main thread stalled: \(Self.milliseconds(now - lastTick)) ms between ticks (normally 50)")
        }
        lastTick = now
        let time = synchronizer.currentTime().seconds
        sampleClock(time, now: now)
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
                trace.log(at: currentTime, String(format: "BUFFERING: ran dry (%.2f s demuxed ahead)", status.bufferedUntil - currentTime))
            } else if state == .buffering, status.endOfFile || status.bufferedUntil - currentTime >= Self.resumeAhead {
                synchronizer.setRate(playRate, time: CMTime(seconds: currentTime, preferredTimescale: 90_000))
                state = .playing
                trace.log(at: currentTime, "buffering over")
            }
        }
        traceSecond(status.trace, now: now)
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
    /// Seconds demuxed ahead before playing resumes after buffering or a seek.
    static let resumeAhead: TimeInterval = 1.5

    public func selectSubtitleTrack(_ id: TrackID?) async throws {
        guard let pipeline else { return }
        subtitleSelection += 1
        let selection = subtitleSelection
        activeEmbedded = nil
        activeSidecar = nil
        activeASS = nil
        selectedSubtitleTrack = nil
        currentSubtitle = nil
        guard let id else { return }
        if let stream = embeddedSubtitles[id], pipeline.ass.hasEmbedded(stream) {
            activeASS = .embedded(stream)
        } else if let stream = embeddedSubtitles[id] {
            activeEmbedded = (stream, pipeline.cues.version(of: stream), pipeline.cues.timeline(for: stream))
        } else if let sidecar = sidecars[id], styledASS, ["ass", "ssa"].contains(sidecar.format.lowercased()) {
            let ass = pipeline.ass
            if !ass.hasSidecar(sidecar.trackID.rawValue) {
                let data = try await sidecarLoader.data(for: sidecar)
                // Off the main actor: a long typeset script takes a while to parse.
                try await Task.detached(priority: .userInitiated) { try ass.addSidecar(sidecar.trackID.rawValue, data: data) }.value
            }
            guard selection == subtitleSelection, self.pipeline === pipeline else { return }
            activeASS = .sidecar(sidecar.trackID.rawValue)
        } else if let sidecar = sidecars[id] {
            let timeline = try await sidecarLoader.timeline(for: sidecar)
            // Another selection (or another file) came while it downloaded: that one stands.
            guard selection == subtitleSelection, self.pipeline === pipeline else { return }
            activeSidecar = timeline
        } else {
            return
        }
        selectedSubtitleTrack = id
        assForce = true
        updateSubtitle()
    }

    public func setSubtitleOffset(_ seconds: Double) {
        subtitleOffset = seconds
        updateSubtitle()
    }

    public func setSubtitleCanvasSize(_ pixels: CGSize) {
        guard pixels.width >= 1, pixels.height >= 1, pixels != subtitleCanvas else { return }
        subtitleCanvas = pixels
        updateSubtitle()
    }

    public func setAudioDelay(_ seconds: Double) {
        guard seconds != audioDelay else { return }
        audioDelay = seconds
        guard let pipeline else { return }
        pipeline.restartAudio(selectedAudioTrack.flatMap { audioStreams[$0] }, delay: seconds, at: audioRestartTime)
    }

    private func updateSubtitle() {
        if let pipeline, let key = activeASS {
            renderASS(key, in: pipeline)
        } else if let pipeline, let active = activeEmbedded {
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

    /// Renders the libass subtitle at the current time on `assQueue`; the picture replaces the
    /// current one when libass reports a change. One render at a time; asks meanwhile are folded
    /// into one more, at the time it starts.
    private func renderASS(_ key: ASSSubtitles.Key, in pipeline: NativePipeline) {
        guard !assRendering else {
            assPending = true
            return
        }
        guard let canvas = subtitleCanvas ?? videoSize else { return }
        assRendering = true
        let force = assForce
        assForce = false
        let time = currentTime - subtitleOffset
        let selection = subtitleSelection
        let ass = pipeline.ass
        assQueue.async { [weak self] in
            let images = ass.render(key, at: time, canvas: canvas, force: force)
            Task { @MainActor [weak self] in
                guard let self else { return }
                assRendering = false
                if selection == subtitleSelection, activeASS == key, let images {
                    currentSubtitle = images.isEmpty ? nil : SubtitleText(images: images)
                }
                if assPending, let pipeline = self.pipeline, let key = activeASS {
                    assPending = false
                    renderASS(key, in: pipeline)
                } else {
                    assPending = false
                }
            }
        }
    }
}
