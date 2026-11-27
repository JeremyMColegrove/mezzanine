import AVFoundation
import Combine
import Foundation
import MediaCore
import os

/// AVPlayer behind `PlayerAdapter`: MP4/MOV/M4V with H.264, HEVC (hvc1/dvh1, HDR10, Dolby Vision 5
/// and 8), AAC/AC3/EAC3/ALAC. Native Dolby Vision output and Atmos passthrough come with it.
///
/// **Subtitles are drawn by the app, never by AVPlayer** (`drawsSubtitles == false`): embedded
/// text tracks arrive through `AVPlayerItemLegibleOutput` with native rendering suppressed, and
/// sidecar SRT/WebVTT files are downloaded and parsed here. The current text is `currentSubtitle`.
@MainActor
public final class AVPlayerEngine: NSObject, PlayerAdapter {
    public let engine = EngineChoice.avPlayer
    public let events: AsyncStream<PlayerEvent>
    private let continuation: AsyncStream<PlayerEvent>.Continuation

    /// For the video layer (`AVPlayerLayer`) of the player view.
    public let player = AVPlayer()
    private let session: URLSession
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.AVPlayer")

    public private(set) var state: PlayerState = .idle { didSet { if state != oldValue { continuation.yield(.state(state)) } } }
    public private(set) var currentTime: TimeInterval = 0
    public private(set) var duration: TimeInterval?
    public private(set) var availableAudioTracks: [Track] = []
    public private(set) var availableSubtitleTracks: [Track] = []
    public private(set) var selectedSubtitleTrack: TrackID?
    public private(set) var subtitleOffset: Double = 0
    public private(set) var currentSubtitle: SubtitleText? {
        didSet { if currentSubtitle != oldValue { continuation.yield(.subtitle(currentSubtitle)) } }
    }
    public let drawsSubtitles = false
    public let supportsAudioDelay = false

    private var item: AVPlayerItem?
    private var audibleGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private var audioOptions: [TrackID: AVMediaSelectionOption] = [:]
    private var legibleOptions: [TrackID: AVMediaSelectionOption] = [:]
    private var sidecars: [TrackID: SidecarSubtitle] = [:]
    private var sidecarTimelines: [TrackID: SubtitleTimeline] = [:]
    private var activeTimeline: SubtitleTimeline?
    private var legibleOutput: AVPlayerItemLegibleOutput?
    /// Embedded subtitle changes waiting for their (offset) display time.
    private var scheduledSubtitles: [Task<Void, Never>] = []
    private var timeObserver: Any?
    private var cancellables: Set<AnyCancellable> = []
    private var notificationTokens: [NSObjectProtocol] = []

    /// - Parameter muted: tests play without sound.
    public init(muted: Bool = false, session: URLSession = .shared) {
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        self.session = session
        super.init()
        player.isMuted = muted
        // Track choices are ours (PlaybackSession applies the user's), not the system's.
        player.appliesMediaSelectionCriteriaAutomatically = false
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in MainActor.assumeIsolated { self?.timeControlChanged(status) } }
            .store(in: &cancellables)
    }

    isolated deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        continuation.finish()
    }

    // MARK: Loading

    public func load(_ source: PlayerSource, startAt: TimeInterval) async throws {
        stop()
        guard source.source.headers.isEmpty else {
            // AVURLAsset has no public way to add request headers; backends put credentials in the URL.
            throw fail(.unsupported("AVPlayer can't send request headers"))
        }
        state = .loading
        let asset = AVURLAsset(url: source.source.url)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemLegibleOutput(mediaSubtypesForNativeRepresentation: [])
        output.suppressesPlayerRendering = true
        output.setDelegate(self, queue: .main)
        item.add(output)
        legibleOutput = output
        self.item = item
        observeEnd(of: item)
        player.replaceCurrentItem(with: item)

        do {
            try await waitUntilReady(item)
            let loadedDuration = try await asset.load(.duration).seconds
            duration = loadedDuration.isFinite ? loadedDuration : nil
            audibleGroup = try await asset.loadMediaSelectionGroup(for: .audible)
            legibleGroup = try await asset.loadMediaSelectionGroup(for: .legible)
        } catch let error as PlaybackError {
            throw fail(error)
        } catch {
            throw fail(.cannotOpen(error.localizedDescription))
        }
        guard self.item === item else { throw PlaybackError.engine("replaced while loading") }
        if let duration { continuation.yield(.duration(duration)) }

        buildTracks(sidecars: source.sidecarSubtitles)
        if let legibleGroup { item.select(nil, in: legibleGroup) }
        if startAt > 0 { await seek(to: startAt) }
        state = .paused
    }

    private func waitUntilReady(_ item: AVPlayerItem) async throws {
        var observation: NSKeyValueObservation?
        defer { observation?.invalidate() }
        try await ResumeOnce<Void>.wait(timeout: Timeouts.load, timeoutError: .cannotOpen("timed out opening the file")) { once in
            observation = item.observe(\.status, options: [.initial, .new]) { item, _ in
                let status = item.status
                let message = item.error?.localizedDescription ?? "unknown error"
                Task { @MainActor in
                    switch status {
                    case .readyToPlay: once.resume()
                    case .failed: once.resume(throwing: PlaybackError.cannotOpen(message))
                    default: break
                    }
                }
            }
        }
    }

    private func buildTracks(sidecars sources: [SidecarSubtitle]) {
        audioOptions = [:]
        legibleOptions = [:]
        sidecars = [:]
        availableAudioTracks = (audibleGroup?.options ?? []).enumerated().map { index, option in
            let id = TrackID(rawValue: "audio-\(index)")
            audioOptions[id] = option
            return Track(id: id, kind: .audio, language: option.extendedLanguageTag ?? option.locale?.identifier,
                         title: option.displayName, isDefault: option == audibleGroup?.defaultOption)
        }
        var subtitles: [Track] = (legibleGroup?.options ?? []).filter(Self.isRealSubtitleTrack).enumerated().map { index, option in
            let id = TrackID(rawValue: "embedded-\(index)")
            legibleOptions[id] = option
            return Track(id: id, kind: .subtitle, language: option.extendedLanguageTag ?? option.locale?.identifier,
                         title: option.displayName, isDefault: option == legibleGroup?.defaultOption)
        }
        // Only formats the app can draw are offered (owner decision: no engine switch for subtitles).
        for sidecar in sources where SubtitlePolicy.isOffered(sidecar, on: .avPlayer) {
            sidecars[sidecar.trackID] = sidecar
            subtitles.append(Track(id: sidecar.trackID, kind: .subtitle, language: sidecar.language, title: sidecar.title,
                                   codec: sidecar.format, isExternal: true))
        }
        availableSubtitleTracks = subtitles
        continuation.yield(.tracksChanged)
    }

    /// AVFoundation adds options that aren't tracks in the file (verified on macOS 27): a "Forced"
    /// copy of every text track (only its forced lines), and on-device speech transcription
    /// ("English (US) Transcribed", no media subtype). Neither is offered. Forced-subtitle handling
    /// (M5) will use the backend's `forced` flag on real tracks instead.
    static func isRealSubtitleTrack(_ option: AVMediaSelectionOption) -> Bool {
        !option.mediaSubTypes.isEmpty && !option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
    }

    private func observeEnd(of item: AVPlayerItem) {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.state = .ended }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] notification in
                let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription ?? "playback stopped"
                MainActor.assumeIsolated { self?.state = .failed(.network(message)) }
            },
        ]
    }

    private func fail(_ error: PlaybackError) -> PlaybackError {
        Self.logger.error("Playback failed: \(String(describing: error), privacy: .public)")
        state = .failed(error)
        return error
    }

    // MARK: Transport

    public func play() {
        guard item != nil else { return }
        if state == .ended {
            Task { await seek(to: 0); player.play() }
        } else {
            player.play()
        }
    }

    public func pause() { player.pause() }

    public func seek(to time: TimeInterval) async {
        guard item != nil else { return }
        cancelScheduledSubtitles()
        let target = CMTime(seconds: max(0, time), preferredTimescale: 600)
        await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = player.currentTime().seconds
        if state == .ended { state = .paused }
        updateSidecarSubtitle()
        continuation.yield(.seeked(currentTime))
    }

    public func stop() {
        player.pause()
        cancelScheduledSubtitles()
        if let item, let legibleOutput { item.remove(legibleOutput) }
        player.replaceCurrentItem(with: nil)
        item = nil
        legibleOutput = nil
        audibleGroup = nil
        legibleGroup = nil
        activeTimeline = nil
        sidecarTimelines = [:]
        selectedSubtitleTrack = nil
        availableAudioTracks = []
        availableSubtitleTracks = []
        currentSubtitle = nil
        currentTime = 0
        duration = nil
        state = .idle
    }

    private func tick(_ seconds: TimeInterval) {
        guard item != nil, seconds.isFinite else { return }
        currentTime = seconds
        continuation.yield(.time(seconds))
        updateSidecarSubtitle()
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard item != nil, ![.loading, .idle, .ended].contains(state) else { return }
        if case .failed = state { return }
        switch status {
        case .playing: state = .playing
        case .paused: state = .paused
        case .waitingToPlayAtSpecifiedRate: state = .buffering
        @unknown default: break
        }
    }

    // MARK: Tracks

    public var selectedAudioTrack: TrackID? {
        guard let item, let audibleGroup,
              let option = item.currentMediaSelection.selectedMediaOption(in: audibleGroup) else { return nil }
        return audioOptions.first { $0.value == option }?.key
    }

    public func selectAudioTrack(_ id: TrackID?) {
        guard let item, let audibleGroup else { return }
        item.select(id.flatMap { audioOptions[$0] }, in: audibleGroup)
    }

    public func selectSubtitleTrack(_ id: TrackID?) async throws {
        guard let item else { return }
        cancelScheduledSubtitles()
        currentSubtitle = nil
        activeTimeline = nil
        if let legibleGroup { item.select(nil, in: legibleGroup) }
        selectedSubtitleTrack = nil
        guard let id else { return }

        if let option = legibleOptions[id], let legibleGroup {
            item.select(option, in: legibleGroup)
        } else if let sidecar = sidecars[id] {
            activeTimeline = try await timeline(for: sidecar)
            updateSidecarSubtitle()
        } else {
            return
        }
        selectedSubtitleTrack = id
    }

    private func timeline(for sidecar: SidecarSubtitle) async throws -> SubtitleTimeline {
        if let cached = sidecarTimelines[sidecar.trackID] { return cached }
        do {
            var request = URLRequest(url: sidecar.url, timeoutInterval: 30)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw PlaybackError.cannotOpen("subtitle download failed (HTTP \(http.statusCode))")
            }
            let timeline = SubtitleTimeline(try SubtitleParser.parse(data, format: sidecar.format))
            sidecarTimelines[sidecar.trackID] = timeline
            return timeline
        } catch let error as PlaybackError {
            throw error
        } catch {
            throw PlaybackError.cannotOpen("subtitle: \(error.localizedDescription)")
        }
    }

    public func setSubtitleOffset(_ seconds: Double) {
        subtitleOffset = seconds
        // Embedded cues must arrive early enough to be shown up to `-seconds` before their time.
        legibleOutput?.advanceIntervalForDelegateInvocation = max(0, -seconds)
        updateSidecarSubtitle()
    }

    public func setAudioDelay(_ seconds: Double) {
        Self.logger.info("Audio delay isn't supported by AVPlayer; ignoring")
    }

    private func updateSidecarSubtitle() {
        guard let activeTimeline else { return }
        currentSubtitle = activeTimeline.text(at: currentTime, offset: subtitleOffset)
    }

    // MARK: Embedded subtitles

    fileprivate func received(_ strings: [String], at itemTime: TimeInterval) {
        guard selectedSubtitleTrack.map({ legibleOptions[$0] != nil }) == true else { return }
        let text = strings.isEmpty ? nil : SubtitleText(plain: strings.joined(separator: "\n"))
        let delay = itemTime + subtitleOffset - currentTime
        guard delay > 0.02 else { currentSubtitle = text; return }
        scheduledSubtitles.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.currentSubtitle = text
        })
    }

    private func cancelScheduledSubtitles() {
        scheduledSubtitles.forEach { $0.cancel() }
        scheduledSubtitles = []
    }
}

extension AVPlayerEngine: AVPlayerItemLegibleOutputPushDelegate {
    public nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                                          nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime) {
        let lines = strings.map(\.string)
        let seconds = itemTime.seconds
        MainActor.assumeIsolated { received(lines, at: seconds) }
    }
}
