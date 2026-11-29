import Foundation
import MediaCore
import os

/// Tells the server where playback is (`MediaServerBackend.reportProgress`): on every state change,
/// after seeks, and every `interval` while playing. Best effort: a failed report never interrupts
/// playback.
@MainActor
final class ProgressReporter {
    private let backend: any MediaServerBackend
    private let now: @MainActor () -> TimeInterval
    /// Seconds between reports while playing (the brief: every 10 s).
    let interval: TimeInterval
    private var lastReport: TimeInterval?
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "PlaybackKit.Session")

    init(backend: any MediaServerBackend, interval: TimeInterval, now: @escaping @MainActor () -> TimeInterval) {
        self.backend = backend
        self.interval = interval
        self.now = now
    }

    /// A timeline report is due while playing (after the first report).
    var isDue: Bool {
        guard let lastReport else { return false }
        return now() - lastReport >= interval
    }

    func report(_ state: PlaybackProgress.State, item: MediaItem, position: TimeInterval, duration: TimeInterval,
                playSessionID: String?) async {
        lastReport = now()
        do {
            try await backend.reportProgress(PlaybackProgress(item: item.id, state: state, position: position,
                                                              duration: duration, playSessionID: playSessionID))
        } catch {
            Self.logger.error("Progress report failed: \(String(describing: error), privacy: .public)")
        }
    }
}
