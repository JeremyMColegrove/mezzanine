import Foundation

/// Downloads and parses sidecar subtitle files (SRT, WebVTT), for engines that draw subtitles
/// through the app. Caches one timeline per track.
@MainActor
final class SidecarLoader {
    private let session: URLSession
    private var timelines: [TrackID: SubtitleTimeline] = [:]

    init(session: URLSession) {
        self.session = session
    }

    func removeAll() { timelines = [:] }

    /// Throws `PlaybackError.cannotOpen` when the download or parse fails.
    func timeline(for sidecar: SidecarSubtitle) async throws -> SubtitleTimeline {
        if let cached = timelines[sidecar.trackID] { return cached }
        do {
            let data = try await self.data(for: sidecar)
            // Off the main actor: a full film's SRT takes tens of milliseconds, frames would drop.
            let format = sidecar.format
            let timeline = try await Task.detached(priority: .userInitiated) {
                SubtitleTimeline(try SubtitleParser.parse(data, format: format))
            }.value
            timelines[sidecar.trackID] = timeline
            return timeline
        } catch let error as PlaybackError {
            throw error
        } catch {
            throw PlaybackError.cannotOpen("subtitle: \(error.localizedDescription)")
        }
    }

    /// The file itself (ASS sidecars go to libass whole). Throws `PlaybackError.cannotOpen`.
    func data(for sidecar: SidecarSubtitle) async throws -> Data {
        do {
            var request = URLRequest(url: sidecar.url, timeoutInterval: 30)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw PlaybackError.cannotOpen("subtitle download failed (HTTP \(http.statusCode))")
            }
            return data
        } catch let error as PlaybackError {
            throw error
        } catch {
            throw PlaybackError.cannotOpen("subtitle: \(error.localizedDescription)")
        }
    }
}
