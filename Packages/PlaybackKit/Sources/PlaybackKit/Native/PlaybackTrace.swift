import Foundation

/// The native engine's playback trace, for Debug diagnostics (`NativeEngine.engineLog`, saved with
/// the player's `d` key): one line a second while playing (buffer, frames handed over late, clock
/// against the wall clock, the video renderer's own shown/dropped frames,
/// network), plus events (buffering, main-thread stalls, renderer flushes). Each line starts with
/// the wall-clock time and the playback position, so a stutter seen at a moment can be found.
struct PlaybackTrace {
    static let limit = 4000
    private(set) var lines: [String] = []
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    mutating func log(at position: TimeInterval, _ message: String) {
        lines.append("\(formatter.string(from: Date())) [\(String(format: "%8.3f", position))] \(message)")
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
    }

    mutating func removeAll() { lines = [] }
}
