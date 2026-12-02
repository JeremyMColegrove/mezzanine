import AppCore
import MediaCore
import Testing
@testable import AppUI

@Suite struct AppUITests {
    @Test func libraryTabsMapToLibraryTypes() {
        #expect(MainTab.movies.libraryType == .movie)
        #expect(MainTab.shows.libraryType == .show)
        #expect(MainTab.library.libraryType == .artist)
        #expect(MainTab.library.mode == .listen)
        #expect(MusicSection.songs.itemType == .track)
        #expect(MainTab.playlists.libraryType == .artist)
        #expect(MainTab.playlists.mode == .listen)
        #expect(MainTab.playlists.itemType == nil)
        #expect(MainTab.home.libraryType == nil)
        #expect(MainTab.search.libraryType == nil)
    }

    @Test func ambientColoursBecomeFourCorners() {
        let c = RGBColor(red: 0.1, green: 0.2, blue: 0.3)
        #expect(AmbientColors(topLeft: c, topRight: c, bottomLeft: c, bottomRight: c).swiftUIColors.count == 4)
    }
}
