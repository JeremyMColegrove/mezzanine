import CoreGraphics
import Foundation

/// Subtitle text to draw, with italic and bold runs kept (`inlinePresentationIntent`).
public struct SubtitleText: Sendable, Equatable {
    public var attributed: AttributedString
    /// Picture subtitles (PGS, VobSub, DVB) to draw at their own places; empty for text.
    public var images: [SubtitleImage]

    public init(_ attributed: AttributedString) {
        self.attributed = attributed
        images = []
    }

    public init(plain: String) {
        self.attributed = AttributedString(plain)
        images = []
    }

    public init(images: [SubtitleImage]) {
        attributed = AttributedString()
        self.images = images
    }

    public var plain: String { String(attributed.characters) }
}

/// One picture of a picture-based subtitle.
public struct SubtitleImage: @unchecked Sendable, Equatable {   // CGImage is immutable.
    public let image: CGImage
    /// Where it goes, as fractions of the subtitle canvas, which covers the video picture
    /// (origin top left).
    public let frame: CGRect
    /// The disc marks it forced (shown even with subtitles off, in forced-only mode).
    public let isForced: Bool
    /// A hash of the pixels: the same picture decoded again (after a seek) is equal, a different
    /// one at the same place isn't.
    public let contentHash: UInt64

    /// - Parameter contentHash: nil: the image's identity stands in.
    public init(image: CGImage, frame: CGRect, isForced: Bool = false, contentHash: UInt64? = nil) {
        self.image = image
        self.frame = frame
        self.isForced = isForced
        self.contentHash = contentHash ?? UInt64(UInt(bitPattern: ObjectIdentifier(image).hashValue))
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.contentHash == rhs.contentHash && lhs.frame == rhs.frame && lhs.isForced == rhs.isForced
            && lhs.image.width == rhs.image.width && lhs.image.height == rhs.image.height
    }
}

/// One timed subtitle.
public struct SubtitleCue: Sendable, Equatable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: SubtitleText

    public init(start: TimeInterval, end: TimeInterval, text: SubtitleText) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Cues sorted by start time, for finding what to show at a playback time.
public struct SubtitleTimeline: Sendable, Equatable {
    public let cues: [SubtitleCue]
    /// The longest cue: bounds how far back an earlier-starting cue can still be showing.
    private let longest: TimeInterval

    public init(_ cues: [SubtitleCue]) {
        self.cues = cues.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        longest = cues.map { $0.end - $0.start }.max() ?? 0
    }

    /// Every cue showing at `time` (overlapping cues stack, earliest first), or nil.
    /// `offset` > 0 shows subtitles later.
    public func text(at time: TimeInterval, offset: Double = 0) -> SubtitleText? {
        let time = time - offset
        // First cue starting after `time`; candidates are before it and started within `longest`.
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        var active: [SubtitleCue] = []
        var index = low - 1
        while index >= 0, cues[index].start >= time - longest {
            if cues[index].end > time { active.append(cues[index]) }
            index -= 1
        }
        guard !active.isEmpty else { return nil }
        var joined = AttributedString()
        var images: [SubtitleImage] = []
        for cue in active.reversed() {
            images += cue.text.images
            guard !cue.text.attributed.characters.isEmpty else { continue }
            if !joined.characters.isEmpty { joined.append(AttributedString("\n")) }
            joined.append(cue.text.attributed)
        }
        var text = SubtitleText(joined)
        text.images = images
        return text
    }
}

public enum SubtitleParseError: Error, Equatable, Sendable {
    case unsupportedFormat(String)
    case unreadable
}

/// Parses the sidecar formats the app draws itself: SubRip (.srt) and WebVTT (.vtt).
/// Positioning (VTT cue settings, `{\an8}`) isn't applied yet; every cue is drawn bottom-centre.
public enum SubtitleParser {
    public static func parse(_ data: Data, format: String) throws -> [SubtitleCue] {
        let text = try SubtitleDecoding.string(from: data)
        switch format.lowercased() {
        case "srt", "subrip": return parseSRT(text)
        case "vtt", "webvtt": return parseVTT(text)
        default: throw SubtitleParseError.unsupportedFormat(format)
        }
    }

    static func blocks(_ text: String) -> [[Substring]] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var blocks: [[Substring]] = []
        var current: [Substring] = []
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { blocks.append(current); current = [] }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { blocks.append(current) }
        return blocks
    }

    static func parseSRT(_ text: String) -> [SubtitleCue] {
        blocks(text).compactMap { lines in
            // An index line is optional in practice; find the timing line.
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = timeRange(lines[timing]) else { return nil }
            let body = lines[(timing + 1)...].joined(separator: "\n")
            guard !body.isEmpty else { return nil }
            return SubtitleCue(start: start, end: end, text: SubtitleMarkup.text(body))
        }
    }

    static func parseVTT(_ text: String) -> [SubtitleCue] {
        var text = Substring(text)
        if text.hasPrefix("\u{FEFF}") { text = text.dropFirst() }
        guard text.hasPrefix("WEBVTT") else { return [] }
        return blocks(String(text)).dropFirst().compactMap { lines in
            guard let first = lines.first, !first.hasPrefix("NOTE"), !first.hasPrefix("STYLE"), !first.hasPrefix("REGION"),
                  let timing = lines.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = timeRange(lines[timing]) else { return nil }
            let body = lines[(timing + 1)...].joined(separator: "\n")
            guard !body.isEmpty else { return nil }
            return SubtitleCue(start: start, end: end, text: SubtitleMarkup.text(body))
        }
    }

    /// "00:01:02,500 --> 00:01:04,000 X1:…": cue settings after the end time are ignored.
    static func timeRange(_ line: Substring) -> (TimeInterval, TimeInterval)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2,
              let start = timestamp(parts[0].trimmingCharacters(in: .whitespaces)),
              let endText = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first,
              let end = timestamp(String(endText)), end > start else { return nil }
        return (start, end)
    }

    /// "hh:mm:ss,mmm", "hh:mm:ss.mmm" or "mm:ss.mmm".
    static func timestamp(_ text: String) -> TimeInterval? {
        let fields = text.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard (2...3).contains(fields.count), let last = fields.last, let seconds = Double(last), seconds >= 0 else { return nil }
        var total = seconds
        for (power, field) in fields.dropLast().reversed().enumerated() {
            guard let value = Int(field), value >= 0 else { return nil }
            total += Double(value) * pow(60, Double(power + 1))
        }
        return total
    }
}

/// The inline markup SRT and WebVTT share: `<i>`, `<b>` (kept as italic/bold), `<u>`, `<font>`,
/// `<c.class>`, `<v Speaker>`, `<lang>`, timestamps `<00:00:01.000>` (dropped), ASS-style
/// overrides `{\an8}` in SRT (dropped) and the HTML entities WebVTT allows.
enum SubtitleMarkup {
    static func text(_ markup: String) -> SubtitleText {
        var result = AttributedString()
        var italic = 0, bold = 0
        var index = markup.startIndex
        var run = ""

        func flush() {
            guard !run.isEmpty else { return }
            var piece = AttributedString(decodeEntities(run))
            var intent: InlinePresentationIntent = []
            if italic > 0 { intent.insert(.emphasized) }
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            result.append(piece)
            run = ""
        }

        while index < markup.endIndex {
            let character = markup[index]
            if character == "<", let close = markup[index...].firstIndex(of: ">") {
                let tag = markup[markup.index(after: index)..<close].lowercased()
                flush()
                let closing = tag.hasPrefix("/")
                let name = tag.drop { $0 == "/" }.prefix { $0.isLetter }
                switch name {
                case "i": italic = max(0, italic + (closing ? -1 : 1))
                case "b": bold = max(0, bold + (closing ? -1 : 1))
                default: break
                }
                index = markup.index(after: close)
            } else if character == "{", markup[index...].hasPrefix("{\\"), let close = markup[index...].firstIndex(of: "}") {
                index = markup.index(after: close)
            } else {
                run.append(character)
                index = markup.index(after: index)
            }
        }
        flush()
        return SubtitleText(result)
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
            .replacingOccurrences(of: "&lrm;", with: "\u{200E}")
            .replacingOccurrences(of: "&rlm;", with: "\u{200F}")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// Turns subtitle file bytes into text. Many SRT files aren't UTF-8.
enum SubtitleDecoding {
    static func string(from data: Data) throws -> String {
        // Byte-order marks first: they are unambiguous.
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Let Foundation guess among legacy encodings (Windows-1252, ISO 8859-x, Shift JIS, GB18030…).
        var converted: NSString?
        var lossy = ObjCBool(false)
        let encoding = NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                               convertedString: &converted, usedLossyConversion: &lossy)
        if encoding != 0, let converted { return converted as String }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        throw SubtitleParseError.unreadable
    }
}
