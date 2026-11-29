import CoreGraphics
import Foundation
import ImageIO
import MediaCore
import Observation
import os

/// The server's scrubber pictures for the file playing (Plex BIF), downloaded in the background:
/// playback never waits for them. Decoded pictures are kept for the frames looked at recently.
@MainActor
@Observable
final class ScrubThumbnails {
    private var thumbnails: PreviewThumbnails?
    @ObservationIgnored private var cache: [Int: CGImage] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let logger = Logger(subsystem: StreamarrLog.subsystem, category: "AppCore.Player")

    /// The pictures have arrived.
    var isReady: Bool { thumbnails != nil }

    /// The picture for `time`.
    func image(at time: TimeInterval) -> CGImage? {
        guard let thumbnails, let index = thumbnails.frameIndex(at: time) else { return nil }
        if let cached = cache[index] { return cached }
        guard let data = thumbnails.imageData(at: index),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        if cache.count > 120 { cache.removeAll(keepingCapacity: true) }
        cache[index] = image
        return image
    }

    /// Replaces the pictures with `part`'s (none when the server has none).
    func load(backend: any MediaServerBackend, part: MediaPart?) {
        cancel()
        thumbnails = nil
        cache = [:]
        guard let part, part.hasPreviewThumbnails else { return }
        task = Task { [weak self] in
            do {
                let thumbnails = try await backend.previewThumbnails(for: part)
                guard !Task.isCancelled else { return }
                self?.thumbnails = thumbnails
            } catch {
                Self.logger.info("No preview thumbnails: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
