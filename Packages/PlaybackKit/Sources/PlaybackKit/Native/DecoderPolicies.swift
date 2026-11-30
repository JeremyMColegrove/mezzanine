import Foundation
import VideoToolbox

/// Puts decoded frames (which come out in decode order) back in presentation order. Plain values,
/// so the rules are tested without a decoder (`VideoDecoderPolicyTests`).
///
/// A frame is released once a decode timestamp at or after its start has been fed: nothing earlier
/// can follow, since a frame's decode time never exceeds its presentation time. Demuxers guess
/// decode timestamps for some containers (MKV), and a wrong guess releases a frame too early; the
/// first frame that comes out behind one already released shows it. From then on frames are held
/// to a reorder depth instead (deeper each time it happens again), and the late frame is dropped
/// rather than shown out of order. Streams without decode timestamps use the depth from the start.
struct FrameReorder<Element> {
    static var fallbackDepth: Int { 8 }
    static var maxDepth: Int { 16 }

    /// Not yet released, sorted by start.
    private(set) var held: [(start: TimeInterval, element: Element)] = []
    /// The highest decode time fed since the last flush (seconds).
    private var fedDecodeTime: TimeInterval = -.infinity
    /// The start of the last frame released since the last flush: nothing earlier may follow.
    private var releasedUntil: TimeInterval = -.infinity
    private(set) var trustsDecodeTimes = true
    private(set) var depth = fallbackDepth
    /// Frames that came out after a later frame was released (dropped).
    private(set) var misordered = 0

    private static var tolerance: TimeInterval { 0.0005 }

    /// A decoded frame. Returns false when it came too late (dropped).
    @discardableResult
    mutating func insert(_ element: Element, start: TimeInterval) -> Bool {
        if start < releasedUntil - Self.tolerance {
            misordered += 1
            if trustsDecodeTimes {
                trustsDecodeTimes = false
            } else {
                depth = min(Self.maxDepth, depth + 2)
            }
            return false
        }
        let index = held.firstIndex { $0.start > start } ?? held.endIndex
        held.insert((start, element), at: index)
        return true
    }

    /// A sample was fed with this decode time (nil: it had none).
    mutating func fed(decodeTime: TimeInterval?) {
        if let decodeTime, decodeTime.isFinite { fedDecodeTime = max(fedDecodeTime, decodeTime) }
    }

    /// The held frames no later frame can come before, in presentation order.
    mutating func release() -> [Element] {
        let count: Int
        if trustsDecodeTimes, fedDecodeTime.isFinite {
            let limit = fedDecodeTime + Self.tolerance
            count = held.prefix { $0.start <= limit }.count
        } else {
            count = max(0, held.count - depth)
        }
        guard count > 0 else { return [] }
        releasedUntil = held[count - 1].start
        defer { held.removeFirst(count) }
        return held.prefix(count).map(\.element)
    }

    /// Everything held, at the end of the stream.
    mutating func drain() -> [Element] {
        defer { held.removeAll() }
        return held.map(\.element)
    }

    /// A seek: forget what's held and where output stood. What was learned about the decode
    /// timestamps stays (it's the same file).
    mutating func flush() {
        held.removeAll()
        fedDecodeTime = -.infinity
        releasedUntil = -.infinity
    }
}

/// When the decoder's failures mean more than a damaged frame. A malfunctioning decoder, or a run
/// of failed frames (about a second), rebuilds the session once; a run after that, before enough
/// good frames show it recovered, gives up so the session can fall back to another engine.
struct DecodeFailurePolicy {
    enum Action: Equatable {
        /// A damaged frame: count it and go on.
        case carryOn
        /// Make a new session and re-seek where playback is.
        case rebuild
        /// Stop: the video can't be decoded.
        case giveUp
    }

    static let failureLimit = 24
    static let recoveredAfter = 120

    private(set) var total = 0
    private(set) var lastFailure: OSStatus = noErr
    private var consecutive = 0
    /// Good frames since the last rebuild; nil: no rebuild in effect.
    private var sinceRebuild: Int?

    mutating func failed(_ status: OSStatus) -> Action {
        total += 1
        consecutive += 1
        lastFailure = status
        guard status == kVTVideoDecoderMalfunctionErr || consecutive >= Self.failureLimit else { return .carryOn }
        if sinceRebuild != nil { return .giveUp }
        consecutive = 0
        sinceRebuild = 0
        return .rebuild
    }

    mutating func succeeded() {
        consecutive = 0
        if let count = sinceRebuild {
            sinceRebuild = count + 1 >= Self.recoveredAfter ? nil : count + 1
        }
    }

    /// A seek: frames before it don't count towards a run.
    mutating func flush() {
        consecutive = 0
    }
}
