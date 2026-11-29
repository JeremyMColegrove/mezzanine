import Foundation
import MediaCore

/// The prompts over the picture while one file plays: "Skip intro/credits", auto-skip with its
/// "Watch" undo, and the next-up card with its autoplay countdown. A plain value: the session feeds
/// it the position and carries out what it returns (`Action`), so the rules are testable without
/// a player.
struct MarkerPrompts {
    enum Action: Equatable {
        /// Jump here (auto-skip). Its landing comes back as `update(at:seeked: true)`.
        case seek(to: TimeInterval)
        /// The countdown ended (or the file did) with autoplay on: play this. At most once per file.
        case autoplay(MediaItem)
    }

    /// Seconds the next-up card counts down at the final credits before the next episode plays.
    let countdown: TimeInterval
    private let markers: [Marker]
    private let next: MediaItem?
    private let autoSkip: Set<Marker.Kind>
    private let autoplayNext: Bool

    /// Show a "Skip intro" / "Skip credits" button while set.
    private(set) var skipMarker: Marker?
    /// Offer the next episode while set (from the final credits, or the last 30 s without markers).
    private(set) var nextUp: MediaItem?
    /// With autoplay on: the position at which the next episode starts (the countdown's end).
    private(set) var nextUpAutoplayAt: TimeInterval?
    /// The marker just jumped over by auto-skip, while its "Watch" undo is offered (about 5 s).
    private(set) var autoSkipped: Marker?

    private var dismissedMarker: Marker?
    private var nextUpDismissed = false
    /// Markers auto-skip has already jumped over: seeking back into one plays it.
    private var autoSkippedMarkers: [Marker] = []
    private var autoplayFired = false
    /// A seek landed past the countdown (the user wants the credits): autoplay waits for the end.
    private var autoplayAtEnd = false

    init(markers: [Marker] = [], next: MediaItem? = nil, autoSkip: Set<Marker.Kind> = [], autoplayNext: Bool = false,
         countdown: TimeInterval = PlaybackSession.nextUpCountdown) {
        self.markers = markers
        self.next = next
        self.autoSkip = autoSkip
        self.autoplayNext = autoplayNext
        self.countdown = countdown
    }

    /// The final credits: the last credits marked final, else the last credits.
    private var finalCredits: Marker? {
        markers.last { $0.kind == .credits && $0.isFinal } ?? markers.last { $0.kind == .credits }
    }

    /// The position is `time` (a tick, or where a seek landed with `seeked`).
    mutating func update(at time: TimeInterval, duration: TimeInterval?, seeked: Bool = false) -> [Action] {
        var actions: [Action] = []
        let finalCredits = finalCredits

        // Next episode: at the final credits, or the last 30 s when there are no credits markers.
        let nextUpStart = finalCredits?.start ?? duration.map { $0 - 30 }
        if let next, !nextUpDismissed, let nextUpStart, time >= nextUpStart {
            nextUp = next
            if autoplayNext {
                // Counted from the credits; without markers, the file plays to its end first.
                let countdownEnd = finalCredits.map { $0.start + countdown } ?? duration ?? time
                // Seeking past the countdown is choosing to watch the credits: the end of the file
                // (`ended`) plays the next episode instead.
                if seeked, time >= countdownEnd { autoplayAtEnd = true }
                let end = autoplayAtEnd ? duration : countdownEnd
                nextUpAutoplayAt = end.map { end in duration.map { min(end, $0) } ?? end }
                if let at = nextUpAutoplayAt, time >= at, !seeked, let action = autoplay(next) { actions.append(action) }
            }
        } else if nextUp != nil, let nextUpStart, time < nextUpStart {
            nextUp = nil
            nextUpAutoplayAt = nil
            autoplayFired = false
            autoplayAtEnd = false
        }

        let current = markers.first { marker in
            marker.start <= time && time < marker.end - 1
                && marker != dismissedMarker
                && !(marker == finalCredits && next != nil)   // the next-up prompt replaces "skip credits"
                && [.intro, .credits, .commercial].contains(marker.kind)
        }
        if let dismissed = dismissedMarker, !(dismissed.start <= time && time < dismissed.end) { dismissedMarker = nil }
        if let skipped = autoSkipped, !(skipped.end <= time && time < skipped.end + 5) { autoSkipped = nil }

        if let current, shouldAutoSkip(current, finalCredits: finalCredits) {
            autoSkippedMarkers.append(current)
            autoSkipped = current
            skipMarker = nil
            actions.append(.seek(to: current.end))
            return actions
        }
        if current != skipMarker { skipMarker = current }
        return actions
    }

    /// The file played to its end.
    mutating func ended() -> [Action] {
        guard let next, !nextUpDismissed else { return [] }
        nextUp = next
        return autoplayNext ? autoplay(next).map { [$0] } ?? [] : []
    }

    /// The skip button: where to jump (the marker's end), if one is offered.
    mutating func skip() -> TimeInterval? {
        guard let marker = skipMarker else { return nil }
        dismissedMarker = marker
        skipMarker = nil
        return marker.end
    }

    /// "Watch": back to the start of the marker auto-skip just jumped over; it plays this time.
    mutating func watchSkipped() -> TimeInterval? {
        guard let marker = autoSkipped else { return nil }
        autoSkipped = nil
        dismissedMarker = marker
        return marker.start
    }

    mutating func dismissNextUp() {
        nextUpDismissed = true
        nextUp = nil
        nextUpAutoplayAt = nil
    }

    /// Intro and non-final credits, once each: a marker the user went back into plays.
    /// The final credits are left to the next-up countdown (or play, for a movie's post-credits).
    private func shouldAutoSkip(_ marker: Marker, finalCredits: Marker?) -> Bool {
        guard autoSkip.contains(marker.kind), !autoSkippedMarkers.contains(marker) else { return false }
        if marker.kind == .credits, marker.isFinal || marker == finalCredits { return false }
        return true
    }

    private mutating func autoplay(_ next: MediaItem) -> Action? {
        guard !autoplayFired else { return nil }
        autoplayFired = true
        return .autoplay(next)
    }
}
