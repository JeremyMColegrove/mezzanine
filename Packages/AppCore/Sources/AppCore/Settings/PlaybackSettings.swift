import Foundation
import MediaCore
import PlaybackKit

/// What the user last chose while watching an item (applied when it plays again) or a series
/// (applied to its other episodes).
struct SeriesTrackChoice: Codable, Equatable, Sendable {
    var audioLanguage: String?
    var subtitleLanguage: String?
    var subtitlesOn: Bool
    /// The chosen subtitle was a forced track (signs and foreign lines only).
    var subtitleForced: Bool
    /// The tracks themselves, to tell apart tracks in one language (commentary, SDH). Missing in
    /// choices saved before they were added.
    var audio: TrackHint?
    var subtitle: TrackHint?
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
        keepRecent([Keys.series(series)], list: Keys.recentSeries)
    }

    func itemChoice(for item: ItemID) -> SeriesTrackChoice? {
        store.value(SeriesTrackChoice.self, forKey: Keys.item(item))
    }

    /// The subtitle offset last set for this item (0 when none).
    func subtitleOffset(for item: ItemID) -> Double {
        store.value(Double.self, forKey: Keys.offset(item)) ?? 0
    }

    func rememberSubtitleOffset(_ seconds: Double, for item: ItemID) {
        store.setValue(abs(seconds) < 0.001 ? nil : seconds, forKey: Keys.offset(item))
    }

    /// The session's preferences for `item`: the settings, overridden by what was chosen last for
    /// the item itself, else in its series, and the item's own subtitle offset.
    func playbackPreferences(for item: MediaItem, system: SystemMediaAccessibility = SystemMediaAccessibility()) -> PlaybackSession.Preferences {
        var preferences = PlaybackSession.Preferences(
            audioLanguage: audioLanguage, subtitleLanguage: subtitleLanguage, subtitleMode: subtitleMode,
            subtitleOffset: subtitleOffset(for: item.id),
            autoSkip: Set([autoSkipIntro ? Marker.Kind.intro : nil, autoSkipCredits ? .credits : nil].compactMap { $0 }),
            autoplayNext: autoplayNext, autoQuality: autoQuality)
        let seriesChoice = item.type == .episode ? item.grandparentID.flatMap(seriesChoice(for:)) : nil
        if let choice = itemChoice(for: item.id) ?? seriesChoice {
            preferences.audioLanguage = choice.audioLanguage ?? audioLanguage
            preferences.audioTrack = choice.audio
            // Subtitles set to Never win over what was chosen before.
            let subtitlesOn = choice.subtitlesOn && subtitleMode != .off
            preferences.subtitleTrack = subtitlesOn ? choice.subtitle : nil
            if subtitlesOn {
                preferences.subtitleLanguage = choice.subtitleLanguage ?? subtitleLanguage
                preferences.subtitleMode = choice.subtitleForced ? .forcedOnly : .always
            } else {
                // Turned off: forced lines (foreign dialogue) still show, unless subtitles are off everywhere.
                preferences.subtitleMode = subtitleMode == .off ? .off : .forcedOnly
            }
        } else if system.captionsOn && subtitleMode == .automatic {
            // The system asks for captions and nothing here says otherwise (Automatic is the
            // default; Off, Forced Only or a choice remembered for this title win).
            preferences.subtitleMode = .always
            preferences.subtitleLanguage = subtitleLanguage ?? Self.systemLanguage
        }
        preferences.prefersSDH = system.prefersSDH
        preferences.prefersAudioDescription = system.prefersAudioDescription
        return preferences
    }

    /// Stores what the user just chose while playing `item`.
    func remember(_ choice: PlaybackSession.TrackChoice, for item: MediaItem) {
        rememberSubtitleOffset(choice.subtitleOffset, for: item.id)
        let tracks = SeriesTrackChoice(audioLanguage: choice.audioLanguage, subtitleLanguage: choice.subtitleLanguage,
                                       subtitlesOn: choice.subtitlesOn, subtitleForced: choice.subtitleForced,
                                       audio: choice.audio, subtitle: choice.subtitle)
        store.setValue(tracks, forKey: Keys.item(item.id))
        keepRecent([Keys.item(item.id), Keys.offset(item.id)], list: Keys.recentItems)
        guard item.type == .episode, let series = item.grandparentID else { return }
        remember(tracks, for: series)
    }

    // MARK: Keeping the memory small

    /// How many items and series keep their remembered choices. Apple TV keeps app settings in a
    /// small store (UserDefaults has a hard size budget there), and a choice per title played would
    /// otherwise grow forever; the least recently played are forgotten first.
    static let rememberedItemLimit = 400
    static let rememberedSeriesLimit = 200

    /// Moves `keys` (one entry) to the front of `list`, and removes the stored values of entries
    /// that fall off its end. Each entry holds every key of one item, joined by newlines.
    private func keepRecent(_ keys: [String], list: String) {
        let entry = keys.joined(separator: "\n")
        let limit = list == Keys.recentSeries ? Self.rememberedSeriesLimit : Self.rememberedItemLimit
        var recent = store.value([String].self, forKey: list) ?? []
        recent.removeAll { $0 == entry }
        recent.insert(entry, at: 0)
        if recent.count > limit {
            for dropped in recent[limit...] {
                for key in dropped.split(separator: "\n") { store.set(nil, forKey: String(key)) }
            }
            recent.removeLast(recent.count - limit)
        }
        store.setValue(recent, forKey: list)
    }
}
