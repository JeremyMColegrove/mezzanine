import Foundation
import Libmpv

/// Plays a file through libmpv with no video or audio output, as fast as it can decode.
///
/// Milestone 0 uses this to prove that MPVKit links and decodes every fixture format on this
/// platform. The real `MPVEngine` (Milestone 3) replaces it for playback.
struct MPVProbe {
    struct Track: Equatable, Sendable {
        let type: String     // "video", "audio" or "sub"
        let codec: String
        let language: String?
    }

    enum Outcome: Equatable, Sendable {
        case finished                // reached end of file
        case failed(String)          // mpv reported an error
        case timedOut
    }

    struct Result: Sendable {
        var outcome: Outcome = .timedOut
        var furthestTime: Double = 0
        var duration: Double?
        var tracks: [Track] = []
        var chapterCount = 0
    }

    enum ProbeError: Error {
        case createFailed
        case initializeFailed(String)
    }

    static func play(_ url: URL, timeout: TimeInterval = 20) throws -> Result {
        // libmpv refuses to run unless numbers are formatted the C way.
        setlocale(LC_NUMERIC, "C")
        guard let mpv = mpv_create() else { throw ProbeError.createFailed }
        defer { mpv_terminate_destroy(mpv) }

        for (name, value) in [
            ("config", "no"), ("terminal", "no"), ("input-default-bindings", "no"),
            ("vo", "null"), ("ao", "null"), ("untimed", "yes"), ("ao-null-untimed", "yes"),
            // Report only the tracks inside the file; don't pick up sidecar subtitles next to it.
            ("sid", "auto"), ("sub-auto", "no"), ("audio-file-auto", "no"),
        ] {
            mpv_set_option_string(mpv, name, value)
        }
        let status = mpv_initialize(mpv)
        guard status >= 0 else { throw ProbeError.initializeFailed(String(cString: mpv_error_string(status))) }

        mpv_observe_property(mpv, 0, "time-pos", MPV_FORMAT_DOUBLE)
        command(mpv, ["loadfile", url.path])

        var result = Result()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let event = mpv_wait_event(mpv, 0.25)?.pointee else { continue }
            switch event.event_id {
            case MPV_EVENT_FILE_LOADED:
                result.duration = doubleProperty(mpv, "duration")
                result.tracks = tracks(mpv)
                result.chapterCount = Int(doubleProperty(mpv, "chapters") ?? 0)
            case MPV_EVENT_PROPERTY_CHANGE:
                guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee,
                      property.format == MPV_FORMAT_DOUBLE,
                      let value = property.data?.assumingMemoryBound(to: Double.self).pointee else { break }
                result.furthestTime = max(result.furthestTime, value)
            case MPV_EVENT_END_FILE:
                guard let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { break }
                result.outcome = end.reason == MPV_END_FILE_REASON_EOF
                    ? .finished
                    : .failed(String(cString: mpv_error_string(end.error)))
                return result
            default:
                break
            }
        }
        return result
    }

    private static func command(_ mpv: OpaquePointer, _ args: [String]) {
        let owned = args.map { strdup($0) }
        defer { owned.forEach { free($0) } }
        var pointers = owned.map { $0.map { UnsafePointer($0) } } + [nil]
        mpv_command(mpv, &pointers)
    }

    private static func stringProperty(_ mpv: OpaquePointer, _ name: String) -> String? {
        guard let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }

    private static func doubleProperty(_ mpv: OpaquePointer, _ name: String) -> Double? {
        var value = 0.0
        return mpv_get_property(mpv, name, MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    private static func tracks(_ mpv: OpaquePointer) -> [Track] {
        let count = Int(stringProperty(mpv, "track-list/count") ?? "") ?? 0
        return (0..<count).compactMap { index in
            guard let type = stringProperty(mpv, "track-list/\(index)/type") else { return nil }
            return Track(
                type: type,
                codec: stringProperty(mpv, "track-list/\(index)/codec") ?? "unknown",
                language: stringProperty(mpv, "track-list/\(index)/lang")
            )
        }
    }
}
