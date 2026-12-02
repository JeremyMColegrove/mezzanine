import CoreGraphics
import Testing
@testable import AppUI

/// Now Playing on a wide screen: the cover is always the same size for the screen, the song and
/// controls under it; a window too short for them switches to the small-window controls.
@Suite struct NowPlayingStageTests {
    @Test func coverIsAFixedShareOfTheScreen() {
        let layout = NowPlayingScreen.stageLayout(CGSize(width: 1400, height: 900))
        #expect(layout.side == 558 && layout.centerY == 378)
    }

    @Test func tallWindowFitsTheControlsUnderTheCover() {
        #expect(NowPlayingScreen.stageFits(CGSize(width: 1400, height: 900), below: 130, gap: 18))
    }

    @Test func shortWindowDoesNotFit() {
        // Cover bottom 0.73 × 400 = 292; + 18 + 130 = 440 > 400.
        #expect(!NowPlayingScreen.stageFits(CGSize(width: 1200, height: 400), below: 130, gap: 18))
    }

    @Test func narrowWindowFitsWithASmallerCover() {
        // The cover follows the width: 0.62 × 500 = 310, centred at 0.42 × 900.
        #expect(NowPlayingScreen.stageFits(CGSize(width: 500, height: 900), below: 130, gap: 18))
    }
}
