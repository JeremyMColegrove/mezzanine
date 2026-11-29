import Foundation

/// One step applied to decoded pictures before they're shown: upscaling, sharpening, frame
/// interpolation, a learned filter… Stages run in a `FrameChain` on the video feed queue, one
/// picture at a time, so they needn't be thread-safe. They never see seek generations or the clock:
/// the feed drops stale pictures and paces what comes out.
///
/// A stage gives out any number of pictures for each it takes in: one for a filter, two for 2×
/// interpolation, none while it fills its lookahead. Implement `process`; the rest have defaults.
protocol FrameStage: AnyObject {
    /// For diagnostics ("Upscaling", "Sharpening").
    var name: String { get }
    /// How far behind its input the output runs (an interpolator holds one picture to look ahead).
    var latency: TimeInterval { get }
    /// Called once per file before the first picture, with what the previous stage gives out.
    /// Returns what this one gives out (an upscaler's new size, an interpolator's new frame rate).
    /// Throws when it can't work on this input; the chain then leaves it out.
    func configure(input: FrameFormat) throws -> FrameFormat
    func process(_ frame: VideoFrame) throws -> [VideoFrame]
    /// A seek: forget the pictures held.
    func flush()
    /// The end of the file: give out the pictures held.
    func drain() -> [VideoFrame]
}

extension FrameStage {
    var latency: TimeInterval { 0 }
    func configure(input: FrameFormat) throws -> FrameFormat { input }
    func flush() {}
    func drain() -> [VideoFrame] { [] }
}

/// The stages of one file, in order. A stage that fails (configuring, or on a picture) is left out
/// from then on, and pictures go around it: processing is never worth stopping playback for. What
/// was left out, and why, is in `report` (the stats overlay: never silent).
final class FrameChain {
    struct Report: Sendable, Equatable {
        struct Stage: Sendable, Equatable {
            let name: String
            /// Average processing time per input picture, in milliseconds.
            let averageMilliseconds: Double
        }
        var stages: [Stage] = []
        var leftOut: [(name: String, reason: String)] = []

        static func == (lhs: Report, rhs: Report) -> Bool {
            lhs.stages == rhs.stages && lhs.leftOut.map(\.name) == rhs.leftOut.map(\.name)
                && lhs.leftOut.map(\.reason) == rhs.leftOut.map(\.reason)
        }
    }

    private var stages: [any FrameStage]
    private var timing: [ObjectIdentifier: (total: Duration, count: Int)] = [:]
    private(set) var leftOut: [(name: String, reason: String)] = []

    init(_ stages: [any FrameStage] = []) {
        self.stages = stages
    }

    var isEmpty: Bool { stages.isEmpty }
    var latency: TimeInterval { stages.reduce(0) { $0 + $1.latency } }

    /// Configures each stage from the previous one's output. Returns what the chain gives out.
    func configure(input: FrameFormat) -> FrameFormat {
        var format = input
        stages = stages.filter { stage in
            do {
                format = try stage.configure(input: format)
                return true
            } catch {
                leftOut.append((stage.name, String(describing: error)))
                return false
            }
        }
        return format
    }

    func process(_ frame: VideoFrame) -> [VideoFrame] {
        run(from: 0, [frame])
    }

    func flush() {
        stages.forEach { $0.flush() }
    }

    /// Each stage's held pictures, passed through the stages after it, first stage first (a later
    /// stage takes the earlier one's last pictures before giving out its own).
    func drain() -> [VideoFrame] {
        var out: [VideoFrame] = []
        var index = 0
        while index < stages.count {
            out += run(from: index + 1, stages[index].drain())
            index += 1
        }
        return out
    }

    var report: Report {
        Report(stages: stages.map { stage in
            let time = timing[ObjectIdentifier(stage)]
            let average = time.map { $0.count > 0 ? ($0.total / $0.count) / .milliseconds(1) : 0 } ?? 0
            return Report.Stage(name: stage.name, averageMilliseconds: average)
        }, leftOut: leftOut)
    }

    /// Runs `frames` through the stages from `start` on.
    private func run(from start: Int, _ frames: [VideoFrame]) -> [VideoFrame] {
        var frames = frames
        var index = start
        while index < stages.count, !frames.isEmpty {
            let stage = stages[index]
            let began = ContinuousClock.now
            do {
                let inputs = frames.count
                frames = try frames.flatMap { try stage.process($0) }
                let id = ObjectIdentifier(stage)
                let previous = timing[id] ?? (.zero, 0)
                timing[id] = (previous.total + (ContinuousClock.now - began), previous.count + inputs)
                index += 1
            } catch {
                // Left out from now on; this picture goes on without it.
                leftOut.append((stage.name, String(describing: error)))
                stages.remove(at: index)
            }
        }
        return frames
    }
}

/// Gives out what it takes in. Proves the wiring; used by tests.
final class PassthroughStage: FrameStage {
    let name = "Passthrough"
    func process(_ frame: VideoFrame) throws -> [VideoFrame] { [frame] }
}

/// Builds the stages a plan asks for (`VideoPlan.processing`). The planner only asks for stages
/// this build has (`NativeFeature`); one it doesn't know is reported, not guessed at.
enum FrameStageFactory {
    static func chain(for steps: [FrameProcessing]) -> FrameChain {
        FrameChain(steps.compactMap(stage))
    }

    /// No stage is built yet: upscaling, sharpening and interpolation land here, each with its
    /// `NativeFeature` added to `NativeFeature.built`.
    private static func stage(_ step: FrameProcessing) -> (any FrameStage)? {
        switch step {
        case .upscale, .sharpen, .interpolate: nil
        }
    }
}
