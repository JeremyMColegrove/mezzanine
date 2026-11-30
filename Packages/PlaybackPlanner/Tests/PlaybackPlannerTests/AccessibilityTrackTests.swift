import MediaCore
import Testing
@testable import PlaybackPlanner

/// The system's accessibility media preferences (App Store "Captions" and "Audio Descriptions":
/// respect the systemwide setting by default).
@Suite struct AccessibilityTrackTests {
    static func sdh(_ id: String, flag: Bool? = true, title: String? = nil) -> MediaStream {
        var stream = Make.subtitle(id, "srt")
        stream.hearingImpaired = flag
        stream.displayTitle = title
        return stream
    }

    static func describedAudio(_ id: String, language: String = "en") -> MediaStream {
        var stream = Make.audio(id, "eac3", language: language)
        stream.title = "Audio Description"
        return stream
    }

    static func subtitle(prefersSDH: Bool, _ subtitles: [MediaStream]) -> String? {
        let facts = Make.facts("mkv", [Make.video("hevc"), Make.audio("a", "eac3", language: "ja")] + subtitles)
        return PlaybackPlanner.plan(facts, environment: Environments.target, preferences: PlaybackPreferences(
            subtitleLanguage: "en", subtitleMode: .always, prefersSDH: prefersSDH)).subtitles.streamID
    }

    static func audio(prefersAD: Bool, _ audio: [MediaStream], language: String? = "en") -> String? {
        let facts = Make.facts("mkv", [Make.video("hevc")] + audio)
        return PlaybackPlanner.plan(facts, environment: Environments.target, preferences: PlaybackPreferences(
            audioLanguage: language, prefersAudioDescription: prefersAD)).audio?.streamID
    }

    @Test func sdhWinsOnlyWhenTheSystemAsks() {
        let tracks = [Make.subtitle("plain", "srt"), Self.sdh("sdh")]
        #expect(Self.subtitle(prefersSDH: true, tracks) == "sdh")
        #expect(Self.subtitle(prefersSDH: false, tracks) == "plain")
        // File order doesn't matter.
        #expect(Self.subtitle(prefersSDH: false, tracks.reversed()) == "plain")
    }

    @Test func sdhFromTheTrackNameWhenTheBackendHasNoFlag() {
        let named = Self.sdh("named", flag: nil, title: "English SDH")
        #expect(named.isSDH)
        #expect(Self.subtitle(prefersSDH: true, [Make.subtitle("plain", "srt"), named]) == "named")
        // The backend's "no" beats the name.
        #expect(!Self.sdh("x", flag: false, title: "English SDH").isSDH)
    }

    @Test func onlySDHStillShowsWithoutThePreference() {
        #expect(Self.subtitle(prefersSDH: false, [Self.sdh("sdh")]) == "sdh")
    }

    @Test func audioDescriptionNeverPickedByItself() {
        var described = Self.describedAudio("ad")
        described.isDefault = true   // even when the file marks it default
        let main = Make.audio("main", "eac3", language: "en")
        #expect(Self.audio(prefersAD: false, [described, main]) == "main")
        #expect(Self.audio(prefersAD: false, [described, main], language: nil) == "main")
    }

    @Test func audioDescriptionPickedWhenTheSystemAsks() {
        let tracks = [Make.audio("main", "eac3", language: "en", isDefault: true), Self.describedAudio("ad")]
        #expect(Self.audio(prefersAD: true, tracks) == "ad")
        #expect(Self.audio(prefersAD: true, tracks, language: nil) == "ad")
        // Only in the main track's language.
        let japanese = [Make.audio("main", "eac3", language: "en", isDefault: true), Self.describedAudio("ad-ja", language: "ja")]
        #expect(Self.audio(prefersAD: true, japanese, language: nil) == "main")
    }

    @Test func theServersSelectionStillWins() {
        let tracks = [Make.audio("main", "eac3", language: "en"), Make.audio("chosen", "ac3", language: "en", selected: true),
                      Self.describedAudio("ad")]
        #expect(Self.audio(prefersAD: true, tracks) == "chosen")
    }
}
