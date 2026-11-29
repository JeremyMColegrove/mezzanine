import Foundation

/// What the session knows about seeks in flight. Every seek goes through it, whoever asks (the
/// user, the skip buttons, auto-skip, a quality switch):
///
/// - The position shows a seek's target at once; the engine's time reports from before it landed
///   are stale and ignored (`isStale`) until one comes near the target.
/// - While the file opens there is no player yet: a seek moves where playing starts (`starting`),
///   and the picture stays black until it lands (the old start isn't worth a glimpse).
/// - While a track change reopens a conversion, a seek moves where the new stream starts (`reopening`).
struct SeekTracker {
    /// How far from a seek's target a time report can be and still come from after it landed.
    static let tolerance: TimeInterval = 2
    /// A seek that never lands near its target (the engine clamped it) stops filtering after this.
    static let giveUp: TimeInterval = 10

    /// Where the seek the session asked for is going, until the engine gets there.
    private(set) var target: TimeInterval?
    private var requestedAt: TimeInterval = 0
    /// While `start` opens the file: where playing starts.
    private(set) var starting: TimeInterval?
    /// While a track change reopens the conversion: where the new one starts.
    private(set) var reopening: TimeInterval?
    /// Keep the picture black: a seek during the first opening is under way.
    private(set) var hidesPicture = false

    // MARK: Seeking

    /// A seek before there is a player. Taken (true) only while the file opens: it starts there.
    mutating func seekWhileOpening(to time: TimeInterval, now: TimeInterval) -> Bool {
        guard starting != nil else { return false }
        starting = time
        target = time
        requestedAt = now
        hidesPicture = true
        return true
    }

    /// A seek on the player.
    mutating func seek(to time: TimeInterval, now: TimeInterval) {
        target = time
        requestedAt = now
        if reopening != nil { reopening = time }   // the stream opening goes there instead
    }

    /// A time (or landing) the engine reported for before the seek landed. One near the target
    /// (or any, once the seek is too old) means it has landed.
    mutating func isStale(_ time: TimeInterval, now: TimeInterval) -> Bool {
        guard let target else { return false }
        if abs(time - target) <= Self.tolerance || now - requestedAt > Self.giveUp {
            landed()
            return false
        }
        return true
    }

    /// The seek landed (`.seeked` that isn't stale).
    mutating func landed() {
        target = nil
        hidesPicture = false
    }

    /// Another player's events from now on: a seek on the old one doesn't concern it; a seek made
    /// while the file opened is this player's, though.
    mutating func playerChanged() {
        if starting == nil { target = nil }
    }

    // MARK: Opening

    mutating func beginOpening(at position: TimeInterval) {
        target = nil
        starting = position
        hidesPicture = false
    }

    /// Where playing starts now that the file is open (moved by a seek meanwhile), once.
    mutating func takeStart() -> TimeInterval? {
        defer { starting = nil }
        return starting
    }

    /// Opening is over; `opened`: a player plays (else nothing is left to hide).
    mutating func endOpening(opened: Bool) {
        starting = nil
        if !opened { hidesPicture = false }
    }

    /// Back where it opened: nothing to wait for.
    mutating func showPicture() {
        hidesPicture = false
    }

    mutating func beginReopening(at position: TimeInterval) { reopening = position }
    mutating func endReopening() { reopening = nil }
}
