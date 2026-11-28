import Foundation

/// Small pictures of a video at regular times, for the scrubber. Each picture is an encoded image
/// (JPEG) inside `data`.
public struct PreviewThumbnails: Sendable, Equatable {
    public struct Frame: Sendable, Equatable {
        /// Seconds into the video.
        public let time: TimeInterval
        /// The picture's bytes within `data`.
        public let range: Range<Int>

        public init(time: TimeInterval, range: Range<Int>) {
            self.time = time
            self.range = range
        }
    }

    public let data: Data
    /// In time order.
    public let frames: [Frame]

    public init(data: Data, frames: [Frame]) {
        self.data = data
        self.frames = frames
    }

    /// The index of the last picture at or before `time` (the first one before it starts).
    public func frameIndex(at time: TimeInterval) -> Int? {
        guard !frames.isEmpty else { return nil }
        var low = 0
        var high = frames.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if frames[mid].time <= time { low = mid } else { high = mid - 1 }
        }
        return low
    }

    /// The encoded picture for frame `index`.
    public func imageData(at index: Int) -> Data? {
        guard frames.indices.contains(index) else { return nil }
        let range = frames[index].range
        guard range.lowerBound >= 0, range.upperBound <= data.count else { return nil }
        return data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
    }
}
