import SwiftUI

/// Shared visual tokens. Components (posters, rows, hero banner) arrive with the screens that use them.
public enum Theme {
    public enum Spacing {
        public static let small: CGFloat = 8
        public static let medium: CGFloat = 16
        public static let large: CGFloat = 32
    }

    /// Poster artwork is 2:3 across Plex libraries.
    public static let posterAspectRatio: CGFloat = 2.0 / 3.0

    /// Episode stills and backdrops.
    public static let landscapeAspectRatio: CGFloat = 16.0 / 9.0
    public static let cornerRadius: CGFloat = 8

    public static let accent = Color(red: 0.90, green: 0.63, blue: 0.05)
}
