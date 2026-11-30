import QuartzCore
import Testing
@testable import AppUI

/// The player view's video layers: the stream about to take over sits under the playing one, and
/// the cut takes the top layer away rather than moving the new one (moving a video layer out of
/// the tree and back can cost it a frame).
@MainActor
@Suite struct LayerSlotsTests {
    /// Counts how often it leaves its superlayer.
    final class Watched: CALayer {
        var removals = 0
        override func removeFromSuperlayer() {
            removals += 1
            super.removeFromSuperlayer()
        }
    }

    @Test func theStandbyGoesUnderThePlayingLayer() {
        let host = CALayer(), slots = LayerSlots()
        let playing = CALayer(), standby = Watched()
        _ = slots.set(main: playing, standby: nil, in: host)
        let changed = slots.set(main: playing, standby: standby, in: host)
        #expect(changed?.main == false && changed?.standby == true)
        #expect(host.sublayers?.map(ObjectIdentifier.init) == [ObjectIdentifier(standby), ObjectIdentifier(playing)])
    }

    @Test func theCutTakesTheTopLayerAwayAndLeavesTheNewOneWhereItIs() {
        let host = CALayer(), slots = LayerSlots()
        let playing = Watched(), standby = Watched()
        _ = slots.set(main: playing, standby: standby, in: host)
        #expect(slots.promoteStandby(in: host))
        #expect(standby.removals == 0, "not moved")
        #expect(playing.removals == 1)
        #expect(host.sublayers?.count == 1)
        #expect(host.sublayers?.first === standby)
        #expect(slots.main === standby && slots.standby == nil)
        // The view's next update says the same: nothing to do.
        #expect(slots.set(main: standby, standby: nil, in: host) == nil)
    }

    @Test func nothingToPromoteWithoutAStandby() {
        let host = CALayer(), slots = LayerSlots()
        _ = slots.set(main: CALayer(), standby: nil, in: host)
        #expect(!slots.promoteStandby(in: host))
    }
}
