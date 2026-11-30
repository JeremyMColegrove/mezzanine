import Foundation

/// Notices a connection too slow for the file: a real stall is the buffer running dry while
/// playing for more than `minimumStall` seconds (not the wait after a seek or while opening); two of
/// them within `window` seconds call for a lower quality (the brief: 2 s, twice in 60 s).
public struct StallDetector: Sendable, Equatable {
    public var minimumStall: TimeInterval = 2
    public var window: TimeInterval = 60
    public var stallsNeeded = 2
    /// Buffering this soon after a seek is the seek's own wait.
    public var seekGrace: TimeInterval = 3

    private var bufferingSince: TimeInterval?
    private var counted = false
    private var ignoreUntil: TimeInterval = -.infinity
    private var stalls: [TimeInterval] = []

    public init() {}

    /// The user (or skip) moved the position.
    public mutating func seeked(at now: TimeInterval) {
        ignoreUntil = now + seekGrace
        bufferingSince = nil
    }

    /// The player ran out of buffer while playing.
    public mutating func bufferingStarted(at now: TimeInterval) {
        guard now >= ignoreUntil, bufferingSince == nil else { return }
        bufferingSince = now
        counted = false
    }

    /// Playing again (or paused/stopped). Returns true when a lower quality is due.
    public mutating func bufferingEnded(at now: TimeInterval) -> Bool {
        let due = check(at: now)
        bufferingSince = nil
        return due
    }

    /// Call while buffering, too: a stall still going on counts once it passes `minimumStall`.
    public mutating func check(at now: TimeInterval) -> Bool {
        guard let start = bufferingSince, !counted, now - start > minimumStall else { return false }
        counted = true
        stalls = stalls.filter { now - $0 <= window } + [now]
        guard stalls.count >= stallsNeeded else { return false }
        stalls = []
        return true
    }

    /// Buffering, as a real stall, for longer than `minimumStall` right now.
    public func isStalled(at now: TimeInterval) -> Bool {
        bufferingSince.map { now - $0 > minimumStall } ?? false
    }

    public mutating func reset() {
        self = StallDetector()
    }
}
