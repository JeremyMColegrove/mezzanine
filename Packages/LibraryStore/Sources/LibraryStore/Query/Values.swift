import Foundation
import MediaCore

/// A library on one server, as filters name it.
public struct LibraryRef: Hashable, Sendable {
    public let serverID: String
    public let libraryID: String

    public init(serverID: String, libraryID: String) {
        self.serverID = serverID
        self.libraryID = libraryID
    }

    public init(_ library: Library) {
        self.init(serverID: library.serverID, libraryID: library.id)
    }
}

/// Resolution class of a video version, judged from its frame size. Width counts as much as height,
/// so a 3840×1606 scope film is 4K, not 1080p.
public enum VideoResolution: String, CaseIterable, Sendable, Hashable {
    case sd, hd720 = "720p", hd1080 = "1080p", uhd4K = "4k", uhd8K = "8k"

    public init?(width: Int?, height: Int?) {
        guard width != nil || height != nil else { return nil }
        let width = width ?? 0, height = height ?? 0
        self = if width >= 6000 || height >= 3600 { .uhd8K }
            else if width >= 3200 || height >= 1800 { .uhd4K }
            else if width >= 1700 || height >= 1000 { .hd1080 }
            else if width >= 1200 || height >= 700 { .hd720 }
            else { .sd }
    }
}

/// `DynamicRange` without the Dolby Vision profile, for filtering.
public enum DynamicRangeKind: String, CaseIterable, Sendable, Hashable {
    case sdr, hdr10, hdr10Plus, hlg, dolbyVision

    public static let allHDR: Set<DynamicRangeKind> = [.hdr10, .hdr10Plus, .hlg, .dolbyVision]

    public init(_ range: DynamicRange) {
        self = switch range {
        case .sdr: .sdr
        case .hdr10: .hdr10
        case .hdr10Plus: .hdr10Plus
        case .hlg: .hlg
        case .dolbyVision: .dolbyVision
        }
    }
}

/// Case-, diacritic- and width-insensitive text, as stored in the search index and sort keys.
enum SearchText {
    /// The kinds of item in the search index. Episodes and seasons are left out: search finds
    /// titles, and a show's page lists its episodes.
    static let indexedTypes: Set<ItemType> = [.movie, .show, .artist, .album, .track]

    /// `indexedTypes` as an SQL list ('album', 'artist', …).
    static var indexedTypeList: String {
        indexedTypes.map { "'\($0.rawValue)'" }.sorted().joined(separator: ", ")
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// The query's words, folded. Trigram matching needs at least three characters per word.
    static func words(_ query: String) -> [String] {
        fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// An FTS5 phrase for one word: quoted, so punctuation and operators are literal.
    static func phrase(_ word: String) -> String {
        "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
