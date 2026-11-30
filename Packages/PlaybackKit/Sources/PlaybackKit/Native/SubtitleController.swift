import CoreGraphics
import Foundation

/// The native engine's subtitles: which track is shown and what to draw now (`current`), from an
/// embedded stream's cues, a downloaded sidecar, or libass (styled ASS/SSA, rendered as pictures).
/// The app draws `current` over the video.
@MainActor
final class SubtitleController {
    private(set) var selected: TrackID?
    private(set) var current: SubtitleText? {
        didSet { if current != oldValue { onChange(current) } }
    }
    /// Positive values show subtitles later. Kept across files.
    private(set) var offset: Double = 0
    /// The current file's pipeline (its cues and libass); nil when nothing is loaded.
    var pipeline: NativePipeline?
    /// The video's own size, the canvas when the app hasn't given one.
    var videoSize: CGSize?

    private let loader: SidecarLoader
    private let styledASS: Bool
    private let time: @MainActor () -> TimeInterval
    private let onChange: @MainActor (SubtitleText?) -> Void
    /// The picture's size on screen in pixels (`setCanvas`). Kept across files.
    private var canvas: CGSize?
    /// Bumped by every selection (and reset): a sidecar that finishes downloading after a newer
    /// selection is dropped.
    private var selection = 0
    private var activeEmbedded: (stream: Int32, version: Int, timeline: SubtitleTimeline)?
    private var activeSidecar: SubtitleTimeline?
    /// The selected subtitle is styled ASS, drawn by libass (`pipeline.ass`).
    private var activeASS: ASSSubtitles.Key?
    /// The next render draws even if libass sees no change (a new selection shows at once).
    private var forceRender = false
    private lazy var assRenderer = ASSRenderScheduler(
        makeJob: { [weak self] in self?.nextASSJob() },
        deliver: { [weak self] job, images in self?.deliver(job, images) })

    /// - Parameters:
    ///   - styledASS: render ASS/SSA with libass (the app must draw subtitle pictures).
    ///   - time: the playback position now.
    ///   - onChange: every change of `current`.
    init(session: URLSession, styledASS: Bool, time: @escaping @MainActor () -> TimeInterval,
         onChange: @escaping @MainActor (SubtitleText?) -> Void) {
        loader = SidecarLoader(session: session)
        self.styledASS = styledASS
        self.time = time
        self.onChange = onChange
    }

    /// The file stopped: nothing selected, downloads forgotten.
    func reset() {
        selection += 1
        loader.removeAll()
        pipeline = nil
        clearActive()
        videoSize = nil
    }

    private func clearActive() {
        activeEmbedded = nil
        activeSidecar = nil
        activeASS = nil
        selected = nil
        current = nil
    }

    /// nil turns subtitles off. Sidecars are downloaded on first selection, which can throw
    /// `PlaybackError.cannotOpen`.
    func select(_ id: TrackID?, in tracks: NativeTracks) async throws {
        guard let pipeline else { return }
        selection += 1
        let request = selection
        clearActive()
        guard let id else { return }
        if let stream = tracks.embeddedStream(id), pipeline.ass.hasEmbedded(stream) {
            activeASS = .embedded(stream)
        } else if let stream = tracks.embeddedStream(id) {
            activeEmbedded = (stream, pipeline.cues.version(of: stream), pipeline.cues.timeline(for: stream))
        } else if let sidecar = tracks.sidecar(id), styledASS, ["ass", "ssa"].contains(sidecar.format.lowercased()) {
            let ass = pipeline.ass
            if !ass.hasSidecar(sidecar.trackID.rawValue) {
                let data = try await loader.data(for: sidecar)
                // Off the main actor: a long typeset script takes a while to parse.
                try await Task.detached(priority: .userInitiated) { try ass.addSidecar(sidecar.trackID.rawValue, data: data) }.value
            }
            guard request == selection, self.pipeline === pipeline else { return }
            activeASS = .sidecar(sidecar.trackID.rawValue)
        } else if let sidecar = tracks.sidecar(id) {
            let timeline = try await loader.timeline(for: sidecar)
            // Another selection (or another file) came while it downloaded: that one stands.
            guard request == selection, self.pipeline === pipeline else { return }
            activeSidecar = timeline
        } else {
            return
        }
        selected = id
        forceRender = true
        update()
    }

    func setOffset(_ seconds: Double) {
        offset = seconds
        update()
    }

    func setCanvas(_ pixels: CGSize) {
        guard pixels.width >= 1, pixels.height >= 1, pixels != canvas else { return }
        canvas = pixels
        update()
    }

    /// Shows what is due now (every tick, and after seeks and changes).
    func update() {
        if pipeline != nil, activeASS != nil {
            assRenderer.request()
        } else if let pipeline, let active = activeEmbedded {
            let version = pipeline.cues.version(of: active.stream)
            if version != active.version {
                activeEmbedded = (active.stream, version, pipeline.cues.timeline(for: active.stream))
            }
            current = activeEmbedded?.timeline.text(at: time(), offset: offset)
        } else if let activeSidecar {
            current = activeSidecar.text(at: time(), offset: offset)
        } else {
            current = nil
        }
    }

    // MARK: libass

    private func nextASSJob() -> ASSRenderScheduler.Job? {
        guard let pipeline, let key = activeASS, let canvas = canvas ?? videoSize else { return nil }
        defer { forceRender = false }
        return ASSRenderScheduler.Job(key: key, ass: pipeline.ass, time: time() - offset, canvas: canvas,
                                      force: forceRender, selection: selection)
    }

    private func deliver(_ job: ASSRenderScheduler.Job, _ images: [SubtitleImage]?) {
        guard job.selection == selection, activeASS == job.key, let images else { return }
        current = images.isEmpty ? nil : SubtitleText(images: images)
    }
}

/// Renders libass pictures off the main actor, one at a time: asks while a render runs are folded
/// into one more, made when it finishes (at the latest time). A busy typeset sign takes milliseconds.
@MainActor
final class ASSRenderScheduler {
    struct Job: @unchecked Sendable {   // `ASSSubtitles` is safe to render from the render queue.
        let key: ASSSubtitles.Key
        let ass: ASSSubtitles
        let time: TimeInterval
        let canvas: CGSize
        let force: Bool
        let selection: Int
    }

    private let queue = DispatchQueue(label: "app.mezzanine.native.ass", qos: .userInitiated)
    private let makeJob: @MainActor () -> Job?
    private let deliver: @MainActor (Job, [SubtitleImage]?) -> Void
    private var rendering = false
    private var pending = false

    /// - Parameters:
    ///   - makeJob: what to render, asked when a render starts; nil: nothing to render now.
    ///   - deliver: the result (nil: libass saw no change).
    init(makeJob: @escaping @MainActor () -> Job?, deliver: @escaping @MainActor (Job, [SubtitleImage]?) -> Void) {
        self.makeJob = makeJob
        self.deliver = deliver
    }

    func request() {
        guard !rendering else {
            pending = true
            return
        }
        guard let job = makeJob() else {
            pending = false
            return
        }
        rendering = true
        queue.async { [weak self] in
            let images = job.ass.render(job.key, at: job.time, canvas: job.canvas, force: job.force)
            Task { @MainActor [weak self] in
                guard let self else { return }
                rendering = false
                deliver(job, images)
                if pending {
                    pending = false
                    request()
                }
            }
        }
    }
}
