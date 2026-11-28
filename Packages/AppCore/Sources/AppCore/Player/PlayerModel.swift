import DesignSystem
import Foundation
import MediaCore
import Observation
import os
import PlaybackKit
import QuartzCore
#if os(macOS)
import AppKit
#endif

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
    public var currentTime: TimeInterval { session?.currentTime ?? 0 }
    public var duration: TimeInterval { session?.duration ?? item?.duration ?? 0 }

    /// Under the buffering spinner when the connection is slower than the file: "Connection
    /// 3.6 Mbps · this file needs 10.2 Mbps". Poll it while buffering (it isn't observable).
    public var bufferingDetail: String? {
        guard isBuffering, phase == .ready, let speed = session?.player?.networkSpeed, speed > 0,
              let kbps = session?.version?.bitrate, Double(kbps) * 1000 > speed else { return nil }
        return String(format: "Connection %.1f Mbps · this file needs %.1f Mbps", speed / 1_000_000, Double(kbps) / 1000)
    }

    /// The layer to show: the current engine's (it changes when the session falls back to another engine).
    /// The engine still opening the file counts: its layer goes into the window before frames arrive.
    public var videoLayer: CALayer? { (session?.player ?? session?.loadingPlayer)?.videoLayer }

    /// The picture's width ÷ height once the file is open: the Mac window locks to it.
    public var videoAspectRatio: Double? { phase == .ready ? session?.videoAspectRatio : nil }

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

    /// The quality picker's choices. Only the original file for now: server transcoding is the
    /// bandwidth fallback in M5.
    public let qualityOptions = ["Original"]
    public var selectedQuality: String { "Original" }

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
        do {
            let backend = try await library.backend(for: request.item.serverID)
            self.backend = backend
            let detail = try await backend.item(request.item)
            guard !closed else { return }
            item = detail.item
            chapters = detail.chapters
            let version = request.versionID.flatMap { id in detail.item.media.first { $0.id == id } }
            let next = await nextEpisode(after: detail.item)
            let session = library.playback.makeSession(backend)
            self.session = session
            try await session.start(detail, version: version, startAt: request.startAt, next: next)
            guard !closed else {
                await session.stop()
                return
            }
            audioDelay = 0
            phase = .ready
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

    // MARK: Transport

    public func togglePlayPause() {
        guard let session else { return }
        if session.state == .playing || session.state == .buffering { session.pause() } else { session.play() }
    }

    public func seek(to time: TimeInterval) {
        guard let session else { return }
        let target = min(max(0, time), max(0, duration - 1))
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
        #if os(macOS)
        // The refresh rate decides how evenly film frames land (23.976 fps on 60 Hz is uneven by nature).
        report += "\n\nDisplays:"
        for screen in NSScreen.screens {
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            let mode = id.flatMap { CGDisplayCopyDisplayMode($0) }
            report += "\n  \(screen.localizedName): \(mode.map { String(format: "%.3f Hz", $0.refreshRate) } ?? "? Hz") now"
                + ", up to \(screen.maximumFramesPerSecond) fps, EDR headroom \(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)"
                + (screen.minimumRefreshInterval != screen.maximumRefreshInterval ? " (variable refresh / ProMotion)" : "")
                + (screen == NSScreen.main ? " [key window]" : "")
        }
        #endif
        #if os(macOS)
        // Anything else on screen (floating windows, banners, overlays) makes the system composite
        // the screen, taking the video off its direct path; frames can drop then.
        report += "\n\nOn-screen windows (front to back):"
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            let owner = window[kCGWindowOwnerName as String] as? String ?? "?"
            let layer = window[kCGWindowLayer as String] as? Int ?? 0
            let alpha = window[kCGWindowAlpha as String] as? Double ?? 1
            let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
            let name = window[kCGWindowName as String] as? String
            report += "\n  \(owner)\(name.map { " \"\($0)\"" } ?? ""), layer \(layer), alpha \(alpha), \(bounds)"
        }
        #endif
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

    // MARK: Closing

    /// Reports the final position, updates the cache's watch state, and dismisses the player.
    public func close() {
        guard !closed else { return }
        closed = true
        library.playerDidClose(self)
        Task { await finishCurrent() }
    }

    /// Stops without telling the server (sign-out, or another title replacing this one).
    func closeWithoutReporting() {
        closed = true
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
