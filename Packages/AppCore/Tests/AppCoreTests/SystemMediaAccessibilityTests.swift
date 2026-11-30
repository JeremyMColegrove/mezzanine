import Foundation
import MediaCore
import PlaybackKit
import Testing
@testable import AppCore

/// The system's caption and audio description settings apply by default; the app's own explicit
/// choices win.
@MainActor
@Suite struct SystemMediaAccessibilityTests {
    let store = InMemorySettingsStore()
    static let movie = PlaybackSettingsTests.movie
    static let captions = SystemMediaAccessibility(captionsOn: true, prefersSDH: true)

    @Test func systemCaptionsTurnSubtitlesOnFromTheDefault() {
        let settings = AppSettings(store: store)
        #expect(settings.subtitleMode == .automatic)
        let preferences = settings.playbackPreferences(for: Self.movie, system: Self.captions)
        #expect(preferences.subtitleMode == .always)
        #expect(preferences.prefersSDH)
    }

    @Test func systemCaptionsFallBackToTheSystemLanguage() {
        let settings = AppSettings(store: store)
        settings.subtitleLanguage = nil
        #expect(settings.playbackPreferences(for: Self.movie, system: Self.captions).subtitleLanguage == AppSettings.systemLanguage)
    }

    @Test func theAppsOwnChoicesWin() {
        let settings = AppSettings(store: store)
        settings.subtitleMode = .off
        #expect(settings.playbackPreferences(for: Self.movie, system: Self.captions).subtitleMode == .off)
        settings.subtitleMode = .forcedOnly
        #expect(settings.playbackPreferences(for: Self.movie, system: Self.captions).subtitleMode == .forcedOnly)
        // A title's remembered "subtitles off" too.
        settings.subtitleMode = .automatic
        settings.remember(PlaybackSession.TrackChoice(audioLanguage: "en", subtitleLanguage: nil, subtitlesOn: false,
                                                      subtitleOffset: 0), for: Self.movie)
        #expect(settings.playbackPreferences(for: Self.movie, system: Self.captions).subtitleMode == .forcedOnly)
    }

    @Test func nothingChangesWithoutSystemPreferences() {
        let settings = AppSettings(store: store)
        let preferences = settings.playbackPreferences(for: Self.movie, system: SystemMediaAccessibility())
        #expect(preferences.subtitleMode == .automatic)
        #expect(!preferences.prefersSDH && !preferences.prefersAudioDescription)
    }

    @Test func audioDescriptionPreferencePassesThrough() {
        let settings = AppSettings(store: store)
        #expect(settings.playbackPreferences(for: Self.movie, system: SystemMediaAccessibility(prefersAudioDescription: true))
            .prefersAudioDescription)
    }

    @Test func readingTheSystemDoesNotCrash() {
        _ = SystemMediaAccessibility.current
    }
}
