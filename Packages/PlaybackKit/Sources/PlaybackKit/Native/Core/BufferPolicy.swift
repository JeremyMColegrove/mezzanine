import Foundation

/// How much is buffered, as the policy sees it (from `NativePipeline.Status`).
struct BufferStatus: Equatable {
    /// How far the active streams are demuxed (playback time).
    var bufferedUntil: TimeInterval
    var endOfFile: Bool
    /// The end of the last sample of the active streams, once the end of the file is reached.
    var endTime: TimeInterval
}

/// When playback stalls to buffer, resumes, or has ended. Pure: no clock, no renderers.
struct BufferPolicy {
    /// Seconds demuxed ahead before playing resumes after buffering or a seek.
    var resumeAhead: TimeInterval = 1.5
    /// Less than this demuxed ahead while playing: stop the clock and buffer.
    var dryThreshold: TimeInterval = 0.1
    /// This close to the end, with the whole file read, it has ended.
    var endTolerance: TimeInterval = 0.05

    enum Decision: Equatable {
        case none
        /// Playback reached the end; the position to show.
        case end(at: TimeInterval)
        /// Ran dry: stop the clock until enough is buffered.
        case stall
        /// Enough is buffered again.
        case resume
    }

    /// While the user wants it playing: what to do at `time`, in `state` (playing or buffering).
    func decide(state: PlayerState, time: TimeInterval, buffer: BufferStatus, duration: TimeInterval?) -> Decision {
        let end = buffer.endTime > 0 ? buffer.endTime : duration ?? .greatestFiniteMagnitude
        if buffer.endOfFile, time >= end - endTolerance {
            return .end(at: min(end, duration ?? end))
        }
        if state == .playing, !buffer.endOfFile, buffer.bufferedUntil - time < dryThreshold {
            return .stall
        }
        if state == .buffering, buffer.endOfFile || buffer.bufferedUntil - time >= resumeAhead {
            return .resume
        }
        return .none
    }

    /// After a seek to `target` landed: whether enough is buffered to start the clock at once
    /// (with only the first frame in, the clock would run ahead of a near-empty queue).
    func canStart(from target: TimeInterval, buffer: BufferStatus) -> Bool {
        buffer.endOfFile || buffer.bufferedUntil - target >= resumeAhead
    }
}
