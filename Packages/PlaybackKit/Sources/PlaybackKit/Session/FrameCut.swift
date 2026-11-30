import Foundation

/// Runs the cut from one stream's picture to another's in a display refresh: the view's display
/// link calls `isCut` for each upcoming refresh with the time it will be on screen
/// (`targetTimestamp`, host clock seconds), and on the first that returns true calls `perform`
/// (the switch: sound moves over) and swaps the layers in the same callback, so that refresh is
/// the first to show the new stream. Implemented by the player view (it owns the layers and the
/// display link); without one the switch happens at once and the view swaps at its next update.
@MainActor
public protocol DisplayCutter: AnyObject {
    /// `perform` returns whether it switched (the layers are swapped only then). Returns false
    /// (without calling `perform`) when no refresh qualified within `timeout`.
    func cut(timeout: TimeInterval, when isCut: @escaping @MainActor (_ targetHostTime: TimeInterval) -> Bool,
             perform: @escaping @MainActor () -> Bool) async -> Bool
}

/// Which display refresh the cut from the old stream to the new one happens at, so that the last
/// frame shown is wholly the old stream's (frame N) and the next wholly the new one's (N + 1): the
/// first refresh at which the old stream moves on to a new frame, and the new stream, read for the
/// same instant, is on that same frame. Pure: fed each refresh's media times by the caller.
struct FrameCut {
    let frameDuration: TimeInterval
    /// After this many frame changes without the two streams on the same frame (their timestamps
    /// a fraction of a frame apart, say), the cut happens at the next frame change regardless.
    var patience = 3

    private var lastOldFrame: Int?
    private var changesSeen = 0
    /// The frames either side of the cut, once it is chosen (for the log): old N, new N + 1.
    private(set) var cutFrames: (old: Int, new: Int)?

    init(frameDuration: TimeInterval) {
        self.frameDuration = frameDuration
    }

    /// The frame showing at media time `time`.
    static func frame(at time: TimeInterval, duration: TimeInterval) -> Int {
        // A hair over, so a time exactly on a boundary (to floating point) counts as the new frame.
        Int(((time + 1e-6) / duration).rounded(.down))
    }

    /// For one refresh, with each stream's media time at the moment it shows: whether to cut here.
    mutating func isCut(old: TimeInterval?, new: TimeInterval?) -> Bool {
        guard let old, let new, frameDuration > 0 else { return false }
        let oldFrame = Self.frame(at: old, duration: frameDuration)
        defer { lastOldFrame = oldFrame }
        guard let last = lastOldFrame, oldFrame > last else { return false }
        let newFrame = Self.frame(at: new, duration: frameDuration)
        changesSeen += 1
        guard newFrame == oldFrame || changesSeen > patience else { return false }
        // The old stream showed `last` up to here; this refresh is the new stream's `newFrame`.
        cutFrames = (old: last, new: newFrame)
        return true
    }
}
