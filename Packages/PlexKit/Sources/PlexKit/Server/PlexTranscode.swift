import Foundation
import MediaCore

/// Plex's universal transcoder as the bandwidth fallback: HLS with H.264 video.
///
/// Verified on the owner's server (2026-11-28): the decision and start calls with this query.
/// Verified too: `offset` (whole-file playlist, conversion starts there), seeking in the playlist
/// (player time stays file time), stop. Still unverified: `subtitles=burn` with `subtitleStreamID`,
/// and `audioStreamID`.
extension PlexServerAPI {
    func transcodedSource(_ request: TranscodeRequest) async throws -> PlaybackSource {
        let session = UUID().uuidString
        let query = Self.transcodeQuery(request, session: session, client: http.client, local: connection.kind == .local)
        // The decision call refuses up front (with a status) what the start call would fail on silently.
        _ = try await http.data(for: Endpoint.request(self, "/video/:/transcode/universal/decision", query))
        return PlaybackSource(url: url(path: "/video/:/transcode/universal/start.m3u8", query: query), playSessionID: session)
    }

    func stopTranscode(_ source: PlaybackSource) async {
        guard let session = source.playSessionID else { return }
        _ = try? await http.data(for: Endpoint.request(self, "/video/:/transcode/universal/stop",
                                                       [URLQueryItem(name: "session", value: session)]))
    }

    /// The query for both decision and start. Carries the client identity, because AVPlayer can't
    /// send headers (the token is added by `url(path:query:)`).
    static func transcodeQuery(_ request: TranscodeRequest, session: String, client: ClientInfo, local: Bool) -> [URLQueryItem] {
        var items: [(String, String?)] = [
            ("path", "/library/metadata/\(request.item.key)"),
            ("mediaIndex", String(request.versionIndex)),
            ("partIndex", String(request.partIndex)),
            ("protocol", "hls"),
            ("fastSeek", "1"),
            ("directPlay", "0"),
            ("directStream", "1"),
            ("directStreamAudio", "1"),
            ("videoQuality", "100"),
            ("maxVideoBitrate", request.quality.maxBitrate.map(String.init)),
            ("videoResolution", request.quality.maxWidth.flatMap { width in request.quality.maxHeight.map { "\(width)x\($0)" } }),
            ("audioBoost", "100"),
            ("subtitleSize", "100"),
            ("location", local ? "lan" : "wan"),
            ("audioStreamID", request.audioStreamID),
            ("subtitleStreamID", request.subtitleStreamID),
            ("subtitles", request.subtitleStreamID == nil ? "none" : "burn"),
            // Verified: the playlist still covers the whole file; conversion just starts here
            // (without it Plex converted from 0:00 and sometimes ran forward to the position: 25 s opens).
            ("offset", request.offset >= 1 ? String(Int(request.offset)) : nil),
            ("session", session),
            ("X-Plex-Session-Identifier", session),
            ("X-Plex-Client-Identifier", client.clientIdentifier),
            ("X-Plex-Product", client.product),
            ("X-Plex-Version", client.version),
            ("X-Plex-Platform", client.platform),
            ("X-Plex-Platform-Version", client.platformVersion),
            ("X-Plex-Device", client.device),
            // Verified 2026-11-28 (PMS 1.43.6): without a profile Plex knows for this client (it has none
            // for "Streamarr" on "macOS"), every decision and start request is refused with HTTP 400.
            ("X-Plex-Client-Profile-Name", "Generic"),
            ("X-Plex-Client-Profile-Extra",
             "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac,ac3,eac3)"),
        ]
        items.removeAll { $0.1 == nil }
        return items.map { URLQueryItem(name: $0.0, value: $0.1) }
    }
}
