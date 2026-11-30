import Foundation
import LibraryStore
import MediaCore

/// Words and numbers for the UI, in one place so the Mac and TV apps say the same thing.
public enum ItemText {
    /// "S1 · E3", optionally "S1 · E3 · Title".
    public static func episodeLabel(_ item: MediaItem, includeTitle: Bool = false) -> String {
        var parts: [String] = []
        if let season = item.parentIndex { parts.append("S\(season)") }
        if let episode = item.index { parts.append("E\(episode)") }
        if includeTitle { parts.append(item.title) }
        return parts.joined(separator: " · ")
    }

    /// "1 h 52 min", "48 min".
    public static func runtime(_ seconds: TimeInterval?) -> String? {
        guard let seconds, seconds > 0 else { return nil }
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    /// "1:02:03" or "2:03".
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// For VoiceOver: "1 hour, 2 minutes, 3 seconds" (a clock's "1:02:03" is read as a time of day).
    public static func spokenDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = total >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.zeroFormattingBehavior = .dropAll   // "1 hour, 3 seconds", not "1 hour, 0 minutes, 3 seconds"
        guard total > 0 else { return "0 seconds" }
        return formatter.string(from: TimeInterval(total)) ?? clock(seconds)
    }

    /// "48 min left".
    public static func remaining(_ item: MediaItem) -> String? {
        guard let position = item.resumePosition, let duration = item.duration, duration > position else { return nil }
        return "\(max(1, Int(((duration - position) / 60).rounded()))) min left"
    }

    /// How far through the item is, 0…1, for progress bars; nil when not started.
    public static func progress(_ item: MediaItem) -> Double? {
        if let position = item.resumePosition, let duration = item.duration, duration > 0, position > 0 {
            return min(1, position / duration)
        }
        if let leaves = item.leafCount, leaves > 0, let viewed = item.viewedLeafCount, viewed > 0, viewed < leaves {
            return Double(viewed) / Double(leaves)
        }
        return nil
    }

    /// Fully watched (for shows: every episode).
    public static func isWatched(_ item: MediaItem) -> Bool {
        if let leaves = item.leafCount, leaves > 0 { return (item.viewedLeafCount ?? 0) >= leaves }
        return item.isWatched
    }

    /// "Dolby Vision", "HDR10", nil for SDR.
    public static func dynamicRange(_ range: DynamicRange?) -> String? {
        switch range {
        case .dolbyVision: "Dolby Vision"
        case .hdr10Plus: "HDR10+"
        case .hdr10: "HDR10"
        case .hlg: "HLG"
        case .sdr, nil: nil
        }
    }

    /// "4K", "1080p"…
    public static func resolution(_ version: MediaVersion) -> String? {
        switch VideoResolution(width: version.width, height: version.height) {
        case .uhd8K: "8K"
        case .uhd4K: "4K"
        case .hd1080: "1080p"
        case .hd720: "720p"
        case .sd: "SD"
        case nil: nil
        }
    }

    public static func videoCodec(_ codec: String?) -> String? {
        switch codec?.lowercased() {
        case nil, "": nil
        case "hevc", "h265": "HEVC"
        case "h264", "avc": "H.264"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "mpeg2video": "MPEG-2"
        case "vc1": "VC-1"
        case let other?: other.uppercased()
        }
    }

    public static func audioCodec(_ codec: String?) -> String? {
        switch codec?.lowercased() {
        case nil, "": nil
        case "truehd", "mlp": "TrueHD"
        case "dca", "dts": "DTS"
        case "eac3": "Dolby Digital Plus"
        case "ac3": "Dolby Digital"
        case "aac": "AAC"
        case "flac": "FLAC"
        case "opus": "Opus"
        case "mp3": "MP3"
        case "alac": "ALAC"
        case "pcm", "lpcm": "PCM"
        case let other?: other.uppercased()
        }
    }

    /// "5.1", "7.1", "Stereo".
    public static func channels(_ count: Int?) -> String? {
        switch count {
        case nil: nil
        case 1: "Mono"
        case 2: "Stereo"
        case let count?: "\(count - 1).1"
        }
    }

    /// Badges for a version: "4K", "Dolby Vision", "Atmos", "TrueHD 7.1".
    public static func badges(_ version: MediaVersion) -> [String] {
        var badges: [String] = []
        if let resolution = resolution(version) { badges.append(resolution) }
        if let range = dynamicRange(version.dynamicRange) { badges.append(range) }
        if version.isAtmos { badges.append("Atmos") }
        let audio = [audioCodec(version.audioCodec), channels(version.audioChannels)].compactMap(\.self).joined(separator: " ")
        if !audio.isEmpty { badges.append(audio) }
        // App Store "Captions"/"Audio Descriptions": people can tell which titles have them.
        let streams = version.parts.flatMap(\.streams)
        if streams.contains(where: \.isSDH) {
            badges.append("SDH")
        } else if streams.contains(where: { $0.kind == .subtitle && !$0.forced }) {
            badges.append("Subtitles")
        }
        if streams.contains(where: \.describesVideo) { badges.append("AD") }
        return badges
    }

    /// A one-line description of a version, for the version picker.
    public static func versionTitle(_ version: MediaVersion) -> String {
        var parts = badges(version)
        if let container = version.container { parts.append(container.uppercased()) }
        if let size = version.parts.compactMap(\.size).reduce(nil, { ($0 ?? 0) + $1 }) {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.isEmpty ? "Version \(version.id)" : parts.joined(separator: " · ")
    }

    /// The server's display title for a track, else its language and codec.
    /// SDH is added when only the backend's flag says so (the name doesn't).
    public static func trackTitle(_ stream: MediaStream) -> String {
        let named: String
        if let title = stream.extendedDisplayTitle ?? stream.displayTitle, !title.isEmpty {
            named = title
        } else {
            let parts = [stream.language ?? stream.languageCode, stream.codec?.uppercased()].compactMap(\.self)
            named = parts.isEmpty ? "Track \(stream.id)" : parts.joined(separator: " · ")
        }
        return stream.isSDH && !named.localizedCaseInsensitiveContains("SDH") ? "\(named) · SDH" : named
    }
}
