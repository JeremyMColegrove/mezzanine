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
        #expect(settings.offerLowerQuality, "the lower-quality offer is on until declined")
        #expect(settings.matchSampleRate, "matching the sample rate is on by default")
        #expect(settings.playbackPreferences(for: Self.movie).autoQuality)
        #expect(!settings.autoSkipIntro && !settings.autoSkipCredits)
        #expect(settings.subtitleStyle == .standard)
        #expect(settings.controlsHideDelay == 4)
        #expect(settings.nowPlayingStyle == .cover, "the record is optional")
        let preferences = settings.playbackPreferences(for: Self.movie)
        #expect(preferences.autoSkip.isEmpty)
        #expect(preferences.subtitleOffset == 0)
    }

    @Test func declinedQualityOfferStaysOff() {
        AppSettings(store: store).offerLowerQuality = false
        #expect(!AppSettings(store: store).offerLowerQuality)
    }

    @Test func settingsPersist() {
        let settings = AppSettings(store: store)
        settings.subtitleStyle = SubtitleStyle(size: .large, color: .yellow, edge: .outline, background: .translucent)
        settings.subtitleLanguage = nil
        settings.audioLanguage = "ja"
        settings.subtitleMode = .forcedOnly
        settings.controlsHideDelay = 8
        settings.autoSkipIntro = true
        settings.autoplayNext = false
        settings.nowPlayingStyle = .record
        let reopened = AppSettings(store: store)
        #expect(reopened.nowPlayingStyle == .record)
        #expect(reopened.subtitleStyle == settings.subtitleStyle)
        #expect(reopened.subtitleLanguage == nil, "an explicit 'none' survives, not replaced by the system language")
        #expect(reopened.audioLanguage == "ja")
        #expect(reopened.subtitleMode == .forcedOnly)
        #expect(reopened.controlsHideDelay == 8)
        // "Never" (0) is a valid choice and survives a reopen.
        settings.controlsHideDelay = AppSettings.neverHideControls
        #expect(AppSettings(store: store).controlsHideDelay == AppSettings.neverHideControls)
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

    @Test func neverWinsOverARememberedSubtitle() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 0, subtitle: TrackHint(streamID: "s3")), for: Self.movie)
        settings.subtitleMode = .off
        let preferences = settings.playbackPreferences(for: Self.movie)
        #expect(preferences.subtitleMode == .off)
        #expect(preferences.subtitleTrack == nil)
    }

    @Test func aForcedTrackChoiceIsRememberedAsForcedOnly() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleForced: true, subtitleOffset: 0), for: Self.episode("11"))
        #expect(settings.playbackPreferences(for: Self.episode("12")).subtitleMode == .forcedOnly)
    }

    @Test func aMovieRemembersItsTracks() {
        let settings = AppSettings(store: store)
        let audio = TrackHint(streamID: "a2", language: "en", title: "Commentary")
        let subtitle = TrackHint(streamID: "s3", language: "en", title: "SDH")
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 0, audio: audio, subtitle: subtitle), for: Self.movie)
        let again = AppSettings(store: store).playbackPreferences(for: Self.movie)
        #expect(again.audioTrack == audio)
        #expect(again.subtitleTrack == subtitle)
        #expect(again.subtitleMode == .always)
    }

    @Test func theEpisodesOwnChoiceWinsOverTheSeries() {
        let settings = AppSettings(store: store)
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "ja", subtitleLanguage: "en", subtitlesOn: true,
                                                      subtitleOffset: 0, audio: TrackHint(streamID: "ja")), for: Self.episode("11"))
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: nil, subtitlesOn: false,
                                                      subtitleOffset: 0, audio: TrackHint(streamID: "en")), for: Self.episode("12"))
        let eleven = settings.playbackPreferences(for: Self.episode("11"))
        #expect(eleven.audioTrack?.streamID == "ja")
        #expect(eleven.subtitleMode == .always)
        let thirteen = settings.playbackPreferences(for: Self.episode("13"))
        #expect(thirteen.audioTrack?.streamID == "en", "the series has the latest choice")
        #expect(thirteen.subtitleTrack == nil)
    }

    @Test func choicesSavedBeforeTrackHintsStillLoad() throws {
        let old = #"{"audioLanguage":"ja","subtitlesOn":false,"subtitleForced":false}"#
        store.set(Data(old.utf8), forKey: AppSettings.Keys.series(Self.show))
        let preferences = AppSettings(store: store).playbackPreferences(for: Self.episode("12"))
        #expect(preferences.audioLanguage == "ja")
        #expect(preferences.audioTrack == nil)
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

    @Test func rememberedChoicesForgetTheLeastRecentlyPlayed() {
        let settings = AppSettings(store: store)
        let choice = PlaybackSession.TrackChoice(audioLanguage: "ja", subtitleLanguage: "en", subtitlesOn: true, subtitleOffset: 1.5)
        let limit = AppSettings.rememberedItemLimit
        let movies = (0..<limit).map { MediaItem(id: ItemID(serverID: "s1", key: "m\($0)"), type: .movie, title: "M\($0)") }
        for movie in movies { settings.remember(choice, for: movie) }
        // Playing the first again keeps it; the second is now the oldest and goes.
        settings.remember(choice, for: movies[0])
        settings.remember(choice, for: MediaItem(id: ItemID(serverID: "s1", key: "new"), type: .movie, title: "New"))
        #expect(settings.itemChoice(for: movies[0].id) != nil)
        #expect(settings.subtitleOffset(for: movies[0].id) == 1.5)
        #expect(settings.itemChoice(for: movies[1].id) == nil, "the least recently played is forgotten")
        #expect(settings.subtitleOffset(for: movies[1].id) == 0, "with its subtitle offset")
        #expect(settings.itemChoice(for: movies[2].id) != nil)
        #expect(store.value([String].self, forKey: AppSettings.Keys.recentItems)?.count == limit)
    }
}
