import Foundation
import Libmpv
import MediaCore
import os
import QuartzCore

/// libmpv behind `PlayerAdapter`: MKV, AVI, WebM, DTS, TrueHD, FLAC, PGS, ASS, VobSub, `hev1`
/// HEVC and anything else AVPlayer can't take. mpv renders every subtitle format itself
/// (`drawsSubtitles == true`).
///
/// One mpv instance per engine, reused across `load` calls. mpv wakes us from its own thread; we
/// drain its events on the main actor.
@MainActor
public final class MPVEngine: PlayerAdapter {
    public let engine = EngineChoice.mpv
    public let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.MPV")

    public private(set) var state: PlayerState = .idle { didSet { if state != oldValue { continuation.yield(.state(state)) } } }
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval?
    public private(set) var availableAudioTracks: [Track] = []
    public private(set) var availableSubtitleTracks: [Track] = []
    public private(set) var subtitleOffset: Double = 0
    public private(set) var currentSubtitle: SubtitleText? {
        didSet { if currentSubtitle != oldValue { continuation.yield(.subtitle(currentSubtitle)) } }
    }
    public let drawsSubtitles = true
    public let supportsAudioDelay = true

    private let mpv: MPVClient
    private let wakeup: MPVWakeup
    /// Kept alive while mpv draws into it.
    private let videoLayer: CAMetalLayer?
    /// mpv track IDs ("aid"/"sid" values) for our TrackIDs.
    private var mpvIDs: [TrackID: String] = [:]
    private var loading: ResumeOnce<Void>?
    private var seeks: [ResumeOnce<Void>] = []
    private var replies: [UInt64: ResumeOnce<Int32>] = [:]
    private var nextReplyID: UInt64 = 1
    private var paused = true
    private var pausedForCache = false
    private var reachedEnd = false

    /// - Parameters:
    ///   - videoLayer: where mpv draws (gpu-next through MoltenVK). Nil decodes without showing
    ///     video (tests). On-screen output is verified in M4, with the player view.
    ///   - muted: no audio output (tests).
    public init(videoLayer: CAMetalLayer? = nil, muted: Bool = false) throws {
        // libmpv refuses to run unless numbers are formatted the C way.
        setlocale(LC_NUMERIC, "C")
        guard let handle = mpv_create() else { throw PlaybackError.engine("mpv_create failed") }
        mpv = MPVClient(handle: handle)
        self.videoLayer = videoLayer
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        wakeup = MPVWakeup()

        for (name, value) in [
            ("config", "no"), ("terminal", "no"), ("input-default-bindings", "no"), ("input-vo-keyboard", "no"), ("osc", "no"),
            // Stay on the last frame at the end, so seeking back works without reloading.
            ("keep-open", "yes"),
            // Exact seeks, and only the tracks we choose: no sidecars found by file name, no auto subtitles.
            ("hr-seek", "yes"), ("sub-auto", "no"), ("audio-file-auto", "no"), ("sid", "no"),
            ("hwdec", "auto-safe"),
            ("ao", muted ? "null" : "auto"),
        ] {
            mpv.setOption(name, value)
        }
        if let videoLayer {
            mpv.setOption("vo", "gpu-next")
            mpv.setOption("gpu-api", "vulkan")
            mpv.setOption("wid", int: Int64(Int(bitPattern: Unmanaged.passUnretained(videoLayer).toOpaque())))
        } else {
            mpv.setOption("vo", "null")
        }
        let status = mpv_initialize(handle)
        guard status >= 0 else {
            mpv_terminate_destroy(handle)
            throw PlaybackError.engine("mpv_initialize: \(MPVClient.errorString(status))")
        }

        mpv.observe("time-pos", MPV_FORMAT_DOUBLE)
        mpv.observe("duration", MPV_FORMAT_DOUBLE)
        mpv.observe("pause", MPV_FORMAT_FLAG)
        mpv.observe("paused-for-cache", MPV_FORMAT_FLAG)
        mpv.observe("eof-reached", MPV_FORMAT_FLAG)
        mpv.observe("sub-text", MPV_FORMAT_STRING)
        mpv.observe("track-list", MPV_FORMAT_NONE)

        wakeup.engine = self
        mpv_set_wakeup_callback(handle, mpvWakeup, Unmanaged.passUnretained(wakeup).toOpaque())
    }

    isolated deinit {
        mpv_set_wakeup_callback(mpv.handle, nil, nil)
        mpv_terminate_destroy(mpv.handle)
        loading?.resume(throwing: PlaybackError.engine("player closed"))
        seeks.forEach { $0.resume() }
        replies.values.forEach { $0.resume(returning: -1) }
        continuation.finish()
    }


    // MARK: Loading

    public func load(_ source: PlayerSource, startAt: TimeInterval) async throws {
        stop()
        state = .loading
        reachedEnd = false
        let headers = source.source.headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ",")
        mpv.setProperty("http-header-fields", headers)
        mpv.setProperty("start", startAt > 0 ? String(format: "%.3f", startAt) : "none")
        mpv.setProperty("pause", flag: true)
        do {
            try await ResumeOnce<Void>.wait(timeout: Timeouts.load, timeoutError: .cannotOpen("timed out opening the file")) { once in
                loading = once
                let status = mpv.command(["loadfile", source.source.url.isFileURL ? source.source.url.path : source.source.url.absoluteString, "replace"])
                if status < 0 {
                    loading = nil
                    once.resume(throwing: PlaybackError.cannotOpen(MPVClient.errorString(status)))
                }
            }
            loading = nil
        } catch let error as PlaybackError {
            loading = nil
            mpv.command(["stop"])
            state = .failed(error)
            Self.logger.error("Load failed: \(String(describing: error), privacy: .public)")
            throw error
        }
        duration = mpv.double("duration")
        if let duration { continuation.yield(.duration(duration)) }

        // Sidecars, added without selecting them ("auto" would pick one).
        var sidecarIDs: [String: TrackID] = [:]
        for sidecar in source.sidecarSubtitles {
            let location = sidecar.url.isFileURL ? sidecar.url.path : sidecar.url.absoluteString
            let status = await commandAsync(["sub-add", location, "auto", sidecar.title ?? sidecar.format, sidecar.language ?? ""])
            if status < 0 {
                Self.logger.error("Couldn't add a sidecar subtitle: \(MPVClient.errorString(status), privacy: .public)")
            } else {
                sidecarIDs[location] = sidecar.trackID
            }
        }
        mpv.setProperty("sid", "no")
        readTracks(sidecars: sidecarIDs)
        currentTime = mpv.double("time-pos") ?? startAt
        state = .paused
    }

    private func readTracks(sidecars: [String: TrackID]) {
        var audio: [Track] = [], subtitles: [Track] = []
        mpvIDs = [:]
        let count = Int(mpv.string("track-list/count") ?? "") ?? 0
        for index in 0..<count {
            let prefix = "track-list/\(index)"
            guard let type = mpv.string("\(prefix)/type"), let mpvID = mpv.string("\(prefix)/id") else { continue }
            let external = mpv.flag("\(prefix)/external") ?? false
            let file = mpv.string("\(prefix)/external-filename")
            let kind: Track.Kind
            let id: TrackID
            switch type {
            case "audio":
                kind = .audio
                id = TrackID(rawValue: "aid-\(mpvID)")
            case "sub":
                kind = .subtitle
                id = file.flatMap { sidecars[$0] } ?? TrackID(rawValue: "sid-\(mpvID)")
            default:
                continue
            }
            mpvIDs[id] = mpvID
            let track = Track(id: id, kind: kind, language: mpv.string("\(prefix)/lang"), title: mpv.string("\(prefix)/title"),
                              codec: mpv.string("\(prefix)/codec"), isDefault: mpv.flag("\(prefix)/default") ?? false,
                              isExternal: external)
            if kind == .audio { audio.append(track) } else { subtitles.append(track) }
        }
        availableAudioTracks = audio
        availableSubtitleTracks = subtitles
        continuation.yield(.tracksChanged)
    }

    private func commandAsync(_ args: [String]) async -> Int32 {
        let id = nextReplyID
        nextReplyID += 1
        defer { replies[id] = nil }
        return (try? await ResumeOnce<Int32>.wait(timeout: Timeouts.command, timeoutError: .engine("mpv command timed out")) { once in
            replies[id] = once
            let status = mpv.commandAsync(args, id: id)
            if status < 0 { once.resume(returning: status) }
        }) ?? -1
    }

    // MARK: Transport

    public func play() {
        guard state != .idle, state != .loading else { return }
        if reachedEnd {
            Task {
                await seek(to: 0)
                mpv.setProperty("pause", flag: false)
            }
        } else {
            mpv.setProperty("pause", flag: false)
        }
    }

    public func pause() {
        mpv.setProperty("pause", flag: true)
    }

    public func seek(to time: TimeInterval) async {
        guard state != .idle, state != .loading else { return }
        // A seek that never reports back (mpv was stopped meanwhile) gives up after the deadline.
        try? await ResumeOnce<Void>.wait(timeout: Timeouts.seek, timeoutError: .engine("seek timed out")) { once in
            seeks.append(once)
            if mpv.command(["seek", String(format: "%.3f", max(0, time)), "absolute+exact"]) < 0 { once.resume() }
        }
        seeks.removeAll { !$0.isPending }
        currentTime = mpv.double("time-pos") ?? time
        continuation.yield(.seeked(currentTime))
    }

    public func stop() {
        mpv.command(["stop"])
        loading?.resume(throwing: PlaybackError.engine("stopped"))
        loading = nil
        mpvIDs = [:]
        availableAudioTracks = []
        availableSubtitleTracks = []
        currentSubtitle = nil
        currentTime = 0
        duration = nil
        reachedEnd = false
        state = .idle
    }

    // MARK: Tracks

    public var selectedAudioTrack: TrackID? { track(forProperty: "aid") }
    public var selectedSubtitleTrack: TrackID? { track(forProperty: "sid") }

    private func track(forProperty name: String) -> TrackID? {
        guard let value = mpv.string(name), value != "no" else { return nil }
        // Audio and subtitle tracks are numbered separately, so "1" can be either.
        let audio = name == "aid"
        return mpvIDs.first { $0.value == value && $0.key.rawValue.hasPrefix("aid-") == audio }?.key
    }

    public func selectAudioTrack(_ id: TrackID?) {
        mpv.setProperty("aid", id.flatMap { mpvIDs[$0] } ?? "no")
    }

    public func selectSubtitleTrack(_ id: TrackID?) async throws {
        guard let id else { mpv.setProperty("sid", "no"); return }
        guard let mpvID = mpvIDs[id] else { throw PlaybackError.cannotOpen("unknown subtitle track \(id)") }
        mpv.setProperty("sid", mpvID)
    }

    public func setSubtitleOffset(_ seconds: Double) {
        subtitleOffset = seconds
        mpv.setProperty("sub-delay", double: seconds)
    }

    public func setAudioDelay(_ seconds: Double) {
        mpv.setProperty("audio-delay", double: seconds)
    }

    // MARK: Events

    fileprivate func drainEvents() {
        while let event = mpv_wait_event(mpv.handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE {
            handle(event)
        }
    }

    private func handle(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { return }
            propertyChanged(String(cString: property.name), property)
        case MPV_EVENT_FILE_LOADED:
            loading?.resume()
            loading = nil
        case MPV_EVENT_END_FILE:
            guard let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { return }
            if end.reason == MPV_END_FILE_REASON_ERROR {
                let error = PlaybackError.cannotOpen(MPVClient.errorString(end.error))
                if let loading {
                    self.loading = nil
                    loading.resume(throwing: error)
                } else {
                    state = .failed(error)
                }
            } else if end.reason == MPV_END_FILE_REASON_EOF {
                reachedEnd = true
                updateState()
            }
        case MPV_EVENT_PLAYBACK_RESTART:
            let waiting = seeks
            seeks = []
            waiting.forEach { $0.resume() }
        case MPV_EVENT_COMMAND_REPLY:
            replies.removeValue(forKey: event.reply_userdata)?.resume(returning: event.error)
        default:
            break
        }
    }

    private func propertyChanged(_ name: String, _ property: mpv_event_property) {
        switch (name, property.format) {
        case ("time-pos", MPV_FORMAT_DOUBLE):
            guard let value = property.data?.assumingMemoryBound(to: Double.self).pointee else { return }
            currentTime = value
            if state != .loading { continuation.yield(.time(value)) }
        case ("duration", MPV_FORMAT_DOUBLE):
            guard let value = property.data?.assumingMemoryBound(to: Double.self).pointee else { return }
            duration = value
        case ("pause", MPV_FORMAT_FLAG):
            paused = property.data?.assumingMemoryBound(to: Int32.self).pointee != 0
            updateState()
        case ("paused-for-cache", MPV_FORMAT_FLAG):
            pausedForCache = property.data?.assumingMemoryBound(to: Int32.self).pointee != 0
            updateState()
        case ("eof-reached", MPV_FORMAT_FLAG):
            reachedEnd = property.data?.assumingMemoryBound(to: Int32.self).pointee != 0
            updateState()
        case ("sub-text", MPV_FORMAT_STRING):
            let text = property.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee.map { String(cString: $0) }
            currentSubtitle = text.flatMap { $0.isEmpty ? nil : SubtitleText(plain: $0) }
        case ("sub-text", _):
            currentSubtitle = nil
        default:
            break
        }
    }

    private func updateState() {
        switch state {
        case .idle, .loading, .failed: return
        default: break
        }
        state = if reachedEnd { .ended }
            else if paused { .paused }
            else if pausedForCache { .buffering }
            else { .playing }
    }
}

/// Bridges mpv's C wakeup callback to the engine without retaining it.
@MainActor private final class MPVWakeup {
    weak var engine: MPVEngine?
}

/// Called by mpv on its own thread whenever events are waiting. Must not be main-actor isolated
/// (a closure written inside the engine would be, and traps): it only hops to the main queue.
private func mpvWakeup(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    nonisolated(unsafe) let pointer = context
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            Unmanaged<MPVWakeup>.fromOpaque(pointer).takeUnretainedValue().engine?.drainEvents()
        }
    }
}
