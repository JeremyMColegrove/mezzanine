import Testing
@testable import AppCore

/// The first play waits for the TV's mode change (`DisplaySwitchGate`).
@MainActor
@Suite struct DisplaySwitchGateTests {
    private func gate() -> DisplaySwitchGate {
        DisplaySwitchGate(startGrace: .milliseconds(150), limit: .seconds(2), settleTime: .milliseconds(50), poll: .milliseconds(5))
    }

    @Test func nothingRequestedDoesNotWait() async {
        let gate = gate()
        let start = ContinuousClock.now
        await gate.settled()
        #expect(ContinuousClock.now - start < .milliseconds(100))
    }

    @Test func waitsForASwitchUnderWayToEnd() async {
        let gate = gate()
        gate.requested()
        gate.began()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            gate.ended()
        }
        let start = ContinuousClock.now
        await gate.settled()
        #expect(!gate.isSwitching)
        #expect(ContinuousClock.now - start >= .milliseconds(300))
    }

    @Test func aFreshRequestGetsTimeToStartItsSwitch() async {
        let gate = gate()
        gate.requested()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            gate.began()
            try? await Task.sleep(for: .milliseconds(200))
            gate.ended()
        }
        let start = ContinuousClock.now
        await gate.settled()
        #expect(ContinuousClock.now - start >= .milliseconds(250))
    }

    @Test func aRequestThatNeverSwitchesWaitsOnlyTheGrace() async {
        // Already in that mode, or Match Content off.
        let gate = gate()
        gate.requested()
        let start = ContinuousClock.now
        await gate.settled()
        #expect(ContinuousClock.now - start < .milliseconds(400))
    }

    @Test func aSwitchThatNeverEndsIsGivenUpOn() async {
        let gate = DisplaySwitchGate(startGrace: .zero, limit: .milliseconds(200), settleTime: .zero, poll: .milliseconds(5))
        gate.began()
        let start = ContinuousClock.now
        await gate.settled()
        #expect(ContinuousClock.now - start < .seconds(1))
    }
}
