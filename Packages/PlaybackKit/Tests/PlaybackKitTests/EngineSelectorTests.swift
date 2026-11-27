import Foundation
import MediaCore
import MediaCoreTestSupport
import Testing
@testable import PlaybackKit

/// `EngineSelector` is a pure function: every fixture combination, the server's real files, and unknowns.
@Suite struct EngineSelectorTests {
    struct Row: CustomTestStringConvertible, Sendable {
        let name: String
        let container: String?
        let video: String?
        var tag: String?
        var bitDepth: Int?
        var range: DynamicRange = .sdr
        var audio: String? = "aac"
        var device = DeviceCapabilities()
        let expected: EngineChoice
        var testDescription: String { name }
    }

    static let rows: [Row] = [
        // The fixture clips (scripts/make-fixtures.sh).
        Row(name: "h264_aac.mp4", container: "mp4", video: "h264", expected: .avPlayer),
        Row(name: "hevc_hvc1.mp4", container: "mp4", video: "hevc", tag: "hvc1", expected: .avPlayer),
        Row(name: "hevc_hdr10.mkv", container: "mkv", video: "hevc", range: .hdr10, expected: .mpv),
        Row(name: "av1.mkv", container: "mkv", video: "av1", expected: .mpv),
        Row(name: "audio_ac3.mkv", container: "mkv", video: "h264", audio: "ac3", expected: .mpv),
        Row(name: "audio_dts.mkv", container: "mkv", video: "h264", audio: "dca", expected: .mpv),
        Row(name: "audio_truehd.mkv", container: "mkv", video: "h264", audio: "truehd", expected: .mpv),
        Row(name: "audio_flac.mkv", container: "mkv", video: "h264", audio: "flac", expected: .mpv),
        Row(name: "multi_track.mp4", container: "mp4", video: "h264", audio: "ac3", expected: .avPlayer),
        Row(name: "sidecar.mp4", container: "mp4", video: "h264", expected: .avPlayer),
        // Containers.
        Row(name: "MOV", container: "mov", video: "h264", expected: .avPlayer),
        Row(name: "M4V, upper case", container: "M4V", video: "H264", audio: "AAC", expected: .avPlayer),
        Row(name: "AVI", container: "avi", video: "h264", expected: .mpv),
        Row(name: "WebM", container: "webm", video: "vp9", expected: .mpv),
        Row(name: "unknown container", container: nil, video: "h264", expected: .mpv),
        // HEVC tags and HDR.
        Row(name: "HEVC hev1 in MP4", container: "mp4", video: "hevc", tag: "hev1", expected: .mpv),
        Row(name: "HEVC without a tag", container: "mp4", video: "hevc", tag: nil, expected: .mpv),
        Row(name: "HDR10 hvc1", container: "mp4", video: "hevc", tag: "hvc1", range: .hdr10, expected: .avPlayer),
        Row(name: "HDR10+ hvc1", container: "mp4", video: "hevc", tag: "hvc1", range: .hdr10Plus, expected: .avPlayer),
        Row(name: "HLG hvc1", container: "mp4", video: "hevc", tag: "hvc1", range: .hlg, expected: .avPlayer),
        Row(name: "DV P5 dvh1", container: "mp4", video: "hevc", tag: "dvh1", range: .dolbyVision(profile: 5), expected: .avPlayer),
        Row(name: "DV P8 hvc1", container: "mp4", video: "hevc", tag: "hvc1", range: .dolbyVision(profile: 8), expected: .avPlayer),
        Row(name: "DV P8 hev1", container: "mp4", video: "hevc", tag: "hev1", range: .dolbyVision(profile: 8), expected: .mpv),
        Row(name: "DV P7 in MP4", container: "mp4", video: "hevc", tag: "dvh1", range: .dolbyVision(profile: 7), expected: .mpv),
        Row(name: "DV profile unknown", container: "mp4", video: "hevc", tag: "dvh1", range: .dolbyVision(profile: nil), expected: .mpv),
        // H.264 bit depth, AV1, other codecs.
        Row(name: "H.264 High 10", container: "mp4", video: "h264", bitDepth: 10, expected: .mpv),
        Row(name: "AV1 MP4, no hardware", container: "mp4", video: "av1", expected: .mpv),
        Row(name: "AV1 MP4, hardware", container: "mp4", video: "av1", device: DeviceCapabilities(decodesAV1: true), expected: .avPlayer),
        Row(name: "MPEG-4 Part 2", container: "mp4", video: "mpeg4", expected: .mpv),
        Row(name: "unknown video codec", container: "mp4", video: nil, expected: .mpv),
        // Audio.
        Row(name: "EAC3", container: "mp4", video: "h264", audio: "eac3", expected: .avPlayer),
        Row(name: "ALAC", container: "mp4", video: "h264", audio: "alac", expected: .avPlayer),
        Row(name: "MP3", container: "mp4", video: "h264", audio: "mp3", expected: .avPlayer),
        Row(name: "DTS in MP4", container: "mp4", video: "h264", audio: "dca", expected: .mpv),
        Row(name: "FLAC in MP4", container: "mp4", video: "h264", audio: "flac", expected: .mpv),
        Row(name: "Opus in MP4", container: "mp4", video: "h264", audio: "opus", expected: .mpv),
        Row(name: "no audio", container: "mp4", video: "h264", audio: nil, expected: .avPlayer),
    ]

    static func media(_ row: Row) -> (MediaVersion, MediaPart, MediaStream?) {
        var video = MediaStream(id: "v", kind: .video)
        video.codec = row.video
        video.codecTag = row.tag
        video.bitDepth = row.bitDepth
        video.dynamicRange = row.range
        var audio = MediaStream(id: "a", kind: .audio)
        audio.codec = row.audio
        var part = MediaPart(id: "p", key: "/file")
        part.container = row.container
        part.streams = [video] + (row.audio == nil ? [] : [audio])
        var version = MediaVersion(id: "m")
        version.container = row.container
        return (version, part, row.audio == nil ? nil : audio)
    }

    @Test(arguments: rows)
    func table(_ row: Row) {
        let (version, part, audio) = Self.media(row)
        #expect(EngineSelector.choose(version: version, part: part, audio: audio, device: row.device) == row.expected)
    }

    @Test func twoVideoStreamsChooseMPV() {
        var (version, part, audio) = Self.media(Self.rows[0])
        part.streams.append(part.streams[0])
        #expect(EngineSelector.choose(version: version, part: part, audio: audio) == .mpv)
    }

    /// The subtitle is never an input: the same file picks the same engine whatever is selected.
    @Test func subtitlesNeverChangeTheEngine() throws {
        let detail = try CanonicalFixtures.load(MediaItemDetail.self, "detail-dv-p8-hdr10plus-mp4")
        let version = try #require(detail.item.media.first)
        var part = try #require(version.parts.first)
        part.streams = part.streams.map { stream in
            var stream = stream
            if stream.kind == .video { stream.codecTag = "hvc1" }
            return stream
        }
        let audio = part.streams.first { $0.kind == .audio }
        #expect(EngineSelector.choose(version: version, part: part, audio: audio) == .avPlayer)
    }

    /// The owner's real files (canonical fixtures from the server).
    @Test(arguments: [("detail-dv-p8-hdr10plus-mp4", EngineChoice.mpv), ("detail-dv-p5-mkv", .mpv),
                      ("detail-dv-p7-truehd-atmos", .mpv), ("detail-hdr10", .mpv), ("detail-movie", .mpv)])
    func serverFiles(name: String, expected: EngineChoice) throws {
        let detail = try CanonicalFixtures.load(MediaItemDetail.self, name)
        let version = try #require(detail.item.media.first)
        let part = try #require(version.parts.first)
        let audio = part.streams.first { $0.kind == .audio && $0.selected } ?? part.streams.first { $0.kind == .audio }
        #expect(EngineSelector.choose(version: version, part: part, audio: audio) == expected)
    }

    @Test func audioSwitchingNeedsMPVForCodecsAVPlayerCantPlay() {
        var dts = MediaStream(id: "a", kind: .audio)
        dts.codec = "dca"
        var eac3 = MediaStream(id: "b", kind: .audio)
        eac3.codec = "eac3"
        #expect(!EngineSelector.engine(.avPlayer, plays: dts))
        #expect(EngineSelector.engine(.avPlayer, plays: eac3))
        #expect(EngineSelector.engine(.mpv, plays: dts))
    }
}

@Suite struct SubtitlePolicyTests {
    static func stream(_ codec: String, external: Bool = false) -> MediaStream {
        var stream = MediaStream(id: codec, kind: .subtitle)
        stream.codec = codec
        if external { stream.key = "/library/streams/1"; stream.format = codec }
        return stream
    }

    @Test(arguments: [("srt", true, true), ("vtt", true, true), ("ass", true, false), ("ssa", true, false), ("smi", true, false),
                      ("mov_text", false, true), ("eia_608", false, true), ("pgs", false, false), ("vobsub", false, false),
                      ("dvd_subtitle", false, false), ("ass", false, false), ("srt", false, false)])
    func avPlayer(codec: String, external: Bool, offered: Bool) {
        #expect(SubtitlePolicy.isOffered(Self.stream(codec, external: external), on: .avPlayer) == offered)
    }

    @Test(arguments: ["srt", "ass", "pgs", "vobsub", "mov_text"])
    func mpvOffersEverything(codec: String) {
        #expect(SubtitlePolicy.isOffered(Self.stream(codec), on: .mpv))
        #expect(SubtitlePolicy.isOffered(Self.stream(codec, external: true), on: .mpv))
    }

    @Test func onlySubtitleStreams() {
        #expect(!SubtitlePolicy.isOffered(MediaStream(id: "a", kind: .audio), on: .mpv))
    }
}
