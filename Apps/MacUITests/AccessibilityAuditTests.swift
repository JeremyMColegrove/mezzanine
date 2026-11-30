import XCTest

/// Xcode's accessibility audit (missing labels, unreachable elements, clipped text, contrast, hit
/// areas) on the Mac app's screens: the automated half of the App Store accessibility labels.
/// The other half is walking the common tasks with VoiceOver and Voice Control by hand.
///
/// Uses whatever sign-in the Debug app has: signed out, the welcome and sign-in screens; signed
/// in, Home and Settings.
@MainActor
final class AccessibilityAuditTests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        sleep(3)   // the launch animation and the first library read
        return app
    }

    func testFirstScreen() throws {
        try audit(launch())
    }

    func testSettings() throws {
        let app = launch()
        let settings = app.menuBars.menuItems["Settings…"]
        try XCTSkipUnless(settings.exists && settings.isEnabled, "Settings needs a signed-in Debug app")
        app.typeKey(",", modifierFlags: .command)
        sleep(1)
        try audit(app)
    }

    /// Issues on artwork (posters, backdrops) come from the pictures, not the app: contrast over a
    /// picture depends on the picture. Everything else must pass.
    private func audit(_ app: XCUIApplication) throws {
        try app.performAccessibilityAudit { issue in
            issue.auditType == .contrast && issue.element?.elementType == .image
        }
    }
}
