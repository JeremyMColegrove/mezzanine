import Foundation

/// How text subtitles look (the player settings). The app draws them this way over AVPlayer and the
/// native engine; MPV is given the same style (PlaybackKit's `PlayerAdapter.setSubtitleStyle`). Styled ASS keeps
/// its own look on MPV, and picture subtitles (PGS, VobSub) are drawn as they are.
public struct SubtitleStyle: Sendable, Equatable, Codable {
    public enum Size: String, Sendable, Codable, CaseIterable {
        case small, medium, large, extraLarge

        /// Letter height as a share of the picture's height.
        public var heightFraction: Double {
            switch self {
            case .small: 0.045
            case .medium: 0.055
            case .large: 0.068
            case .extraLarge: 0.085
            }
        }
    }

    public enum Color: String, Sendable, Codable, CaseIterable {
        case white, yellow

        /// sRGB components, 0–1.
        public var rgb: (red: Double, green: Double, blue: Double) {
            switch self {
            case .white: (1, 1, 1)
            case .yellow: (1, 0.92, 0.25)
            }
        }
    }

    /// The edge drawn around the letters.
    public enum Edge: String, Sendable, Codable, CaseIterable {
        case outline, dropShadow, none
    }

    /// A box behind each subtitle.
    public enum Background: String, Sendable, Codable, CaseIterable {
        case none, translucent, solid

        /// The box's black opacity.
        public var opacity: Double {
            switch self {
            case .none: 0
            case .translucent: 0.55
            case .solid: 1
            }
        }
    }

    public var size: Size
    public var color: Color
    public var edge: Edge
    public var background: Background

    public init(size: Size = .medium, color: Color = .white, edge: Edge = .dropShadow, background: Background = .none) {
        self.size = size
        self.color = color
        self.edge = edge
        self.background = background
    }

    public static let standard = SubtitleStyle()
}

/// When subtitles come on by themselves (no track picked by the user).
public enum SubtitleMode: String, Sendable, Equatable, Codable, CaseIterable {
    /// Never.
    case off
    /// Only a forced track (signs and foreign-language lines): in the subtitle language, else in
    /// the audio's language.
    case forcedOnly
    /// Full subtitles when the audio isn't in the subtitle language, forced ones when it is.
    case automatic
    /// Full subtitles in the subtitle language whenever there are some (forced ones if that's all).
    case always
}
