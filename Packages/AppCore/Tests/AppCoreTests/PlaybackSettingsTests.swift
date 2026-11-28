import Foundation
import MediaCore
import PlaybackKit
import Testing
@testable import AppCore

@MainActor
@Suite struct PlaybackSettingsTests {
    let store = InMemorySettingsStore()

    static let show = ItemID(serverID: "s1", key: "10")
    static func episode(_ key: String) -> MediaItem {
        var item = MediaItem(id: ItemID(serverID: "s1", key: key), type: .episode, title: "E\(key)")
        item.grandparentID = show
        return item
    }
    static let movie = MediaItem(id: ItemID(serverID: "s1", key: "500"), type: .movie, title: "Movie")

    @Test func defaults() {
        let settings = AppSettings(store: store)
        #expect(settings.subtitleMode == .automatic)
        #expect(settings.subtitleLanguage == AppSettings.systemLanguage)
        #expect(settings.audioLanguage == nil)
        #expect(settings.autoplayNext)
        #expect(settings.autoQuality)
        #expect(settings.playbackPreferences(for: Self.movie).autoQuality)
        #expect(!settings.autoSkipIntro && !settings.autoSkipCredits)
        #expect(settings.subtitleStyle == .standard)
        let preferences = settings.playbackPreferences(for: Self.movie)
        #expect(preferences.autoSkip.isEmpty)
        #expect(preferences.subtitleOffset == 0)
    }

    @Test func settingsPersist() {
        let settings = AppSettings(store: store)
        settings.subtitleStyle = SubtitleStyle(size: .large, color: .yellow, edge: .outline, background: .translucent)
        settings.subtitleLanguage = nil
        settings.audioLanguage = "ja"
        settings.subtitleMode = .forcedOnly
        settings.autoSkipIntro = true
        settings.autoplayNext = false
        let reopened = AppSettings(store: store)
        #expect(reopened.subtitleStyle == settings.subtitleStyle)
        #expect(reopened.subtitleLanguage == nil, "an explicit 'none' survives, not replaced by the system language")
        #expect(reopened.audioLanguage == "ja")
        #expect(reopened.subtitleMode == .forcedOnly)
        #expect(reopened.autoSkipIntro)
        #expect(!reopened.autoplayNext)
        #expect(reopened.playbackPreferences(for: Self.movie).autoSkip == [.intro])
    }

    @Test func seriesChoiceAppliesToOtherEpisodes() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "ja", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 0), for: Self.episode("11"))
        let next = settings.playbackPreferences(for: Self.episode("12"))
        #expect(next.audioLanguage == "ja")
        #expect(next.subtitleLanguage == "en")
        #expect(next.subtitleMode == .always)
        // Not for other titles.
        #expect(settings.playbackPreferences(for: Self.movie).audioLanguage == nil)
    }

    @Test func subtitlesTurnedOffForASeriesKeepForcedLines() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: nil, subtitlesOn: false,
                                                      subtitleOffset: 0), for: Self.episode("11"))
        #expect(settings.playbackPreferences(for: Self.episode("12")).subtitleMode == .forcedOnly)
        settings.subtitleMode = .off
        #expect(settings.playbackPreferences(for: Self.episode("12")).subtitleMode == .off)
    }

    @Test func aForcedTrackChoiceIsRememberedAsForcedOnly() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleForced: true, subtitleOffset: 0), for: Self.episode("11"))
        #expect(settings.playbackPreferences(for: Self.episode("12")).subtitleMode == .forcedOnly)
    }

    @Test func subtitleOffsetIsPerItem() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: nil, subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 1.5), for: Self.episode("11"))
        #expect(settings.playbackPreferences(for: Self.episode("11")).subtitleOffset == 1.5)
        #expect(settings.playbackPreferences(for: Self.episode("12")).subtitleOffset == 0)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: nil, subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 0), for: Self.episode("11"))
        #expect(store.data(forKey: AppSettings.Keys.offset(Self.episode("11").id)) == nil, "a zero offset isn't stored")
    }

    @Test func languageOptionsStartWithTheUsersLanguage() {
        let options = AppSettings.languageOptions
        #expect(options.count > 100)
        #expect(options.first?.code == AppSettings.systemLanguage)
        #expect(Set(options.map(\.code)).count == options.count)
    }
}
