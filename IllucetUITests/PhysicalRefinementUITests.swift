import XCTest

/// Explicit opt-in only. Exercises the normal app with the user's saved state;
/// it never passes fixture/reset arguments or deletes media/accounts.
@MainActor
final class PhysicalRefinementUITests: XCTestCase {
    func testDirectShortcutPreview() throws {
        guard ProcessInfo.processInfo.environment["ILLUCET_PHYSICAL_SMOKE"] == "1" else {
            throw XCTSkip("Requires the explicitly authorized iPhone verification invocation")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        selectWorkspaceTab("Settings", in: app)
        let shortcutsRow = app.buttons["Sharing & Shortcuts"]
        for _ in 0..<6 where !shortcutsRow.isHittable { app.swipeDown() }
        XCTAssertTrue(shortcutsRow.waitForExistence(timeout: 4)); shortcutsRow.tap()
        app.buttons["shortcuts.install"].tap()
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 12))
        XCTAssertTrue(shortcuts.buttons["Add Shortcut"].waitForExistence(timeout: 12))
        capture(shortcuts, "Physical direct Add Shortcut preview")
        shortcuts.buttons["Cancel"].firstMatch.tap()
        app.activate()
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
}
