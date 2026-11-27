import Testing
@testable import DesignSystem

@Test func posterAspectRatioIsTwoByThree() {
    #expect(abs(Theme.posterAspectRatio - 2.0 / 3.0) < 0.0001)
}
