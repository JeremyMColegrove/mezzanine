import Foundation
import MediaCore
import PlaybackKit

/// What the user last chose while watching a series: applied to its other episodes.
struct SeriesTrackChoice: Codable, Equatable, Sendable {
    var audioLanguage: String?
    var subtitleLanguage: String?
    var subtitlesOn: Bool
    /// The chosen subtitle was a forced track (signs and foreign lines only).
    var subtitleForced: Bool
}

/// The player settings (Settings → Playback) and what is remembered per series and per item.
extension AppSettings {
    /// A language to choose in the settings: its code and its name in the user's language.
    public struct LanguageOption: Identifiable, Hashable, Sendable {
        public let code: String
        public let name: String
        public var id: String { code }
    }

    /// Every two-letter (ISO 639-1) language, by name; the user's own language first.
    public static let languageOptions: [LanguageOption] = {
        let locale = Locale.current
        let all = Locale.LanguageCode.isoLanguageCodes
            .filter { $0.identifier.count == 2 }
            .compactMap { code -> LanguageOption? in
                guard let name = locale.localizedString(forLanguageCode: code.identifier) else { return nil }
                return LanguageOption(code: code.identifier, name: name.prefix(1).uppercased() + name.dropFirst())
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard let own = systemLanguage, let first = all.first(where: { $0.code == own }) else { return all }
        return [first] + all.filter { $0.code != own }
    }()

    /// Seconds into the final credits at which autoplay starts the next episode.
    public static var nextUpCountdown: Int { Int(PlaybackSession.nextUpCountdown) }

    /// The user's language as a two-letter code ("en").
    static var systemLanguage: String? {
        Locale.preferredLanguages.first.flatMap { Locale.Language(identifier: $0).languageCode?.identifier(.alpha2) }
    }

    // MARK: Remembered per series and per item

    func seriesChoice(for series: ItemID) -> SeriesTrackChoice? {
        store.value(SeriesTrackChoice.self, forKey: Keys.series(series))
    }

    func remember(_ choice: SeriesTrackChoice, for series: ItemID) {
        store.setValue(choice, forKey: Keys.series(series))
    }

    /// The subtitle offset last set for this item (0 when none).
    func subtitleOffset(for item: ItemID) -> Double {
        store.value(Double.self, forKey: Keys.offset(item)) ?? 0
    }

    func rememberSubtitleOffset(_ seconds: Double, for item: ItemID) {
        store.setValue(abs(seconds) < 0.001 ? nil : seconds, forKey: Keys.offset(item))
    }

    /// The session's preferences for `item`: the settings, overridden by what was chosen last in its
    /// series and the item's own subtitle offset.
    func playbackPreferences(for item: MediaItem) -> PlaybackSession.Preferences {
        var preferences = PlaybackSession.Preferences(
            audioLanguage: audioLanguage, subtitleLanguage: subtitleLanguage, subtitleMode: subtitleMode,
            subtitleOffset: subtitleOffset(for: item.id),
            autoSkip: Set([autoSkipIntro ? Marker.Kind.intro : nil, autoSkipCredits ? .credits : nil].compactMap { $0 }),
            autoplayNext: autoplayNext, autoQuality: autoQuality)
        if item.type == .episode, let series = item.grandparentID, let choice = seriesChoice(for: series) {
            preferences.audioLanguage = choice.audioLanguage ?? audioLanguage
            if choice.subtitlesOn {
                preferences.subtitleLanguage = choice.subtitleLanguage ?? subtitleLanguage
                preferences.subtitleMode = choice.subtitleForced ? .forcedOnly : .always
            } else {
                // Turned off: forced lines (foreign dialogue) still show, unless subtitles are off everywhere.
                preferences.subtitleMode = subtitleMode == .off ? .off : .forcedOnly
            }
        }
        return preferences
    }

    /// Stores what the user just chose while playing `item`.
    func remember(_ choice: PlaybackSession.TrackChoice, for item: MediaItem) {
        rememberSubtitleOffset(choice.subtitleOffset, for: item.id)
        guard item.type == .episode, let series = item.grandparentID else { return }
        remember(SeriesTrackChoice(audioLanguage: choice.audioLanguage, subtitleLanguage: choice.subtitleLanguage,
                                   subtitlesOn: choice.subtitlesOn, subtitleForced: choice.subtitleForced), for: series)
    }
}
