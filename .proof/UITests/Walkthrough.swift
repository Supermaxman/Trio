import XCTest

final class Walkthrough: XCTestCase {
    @MainActor func capture(_ name: String) throws {
        let image = XCUIScreen.main.screenshot()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("per85-" + name + ".png")
        try image.pngRepresentation.write(to: url)
        let attachment = XCTAttachment(screenshot: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        Thread.sleep(forTimeInterval: 0.7)
    }

    @MainActor func testMealReview() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "org.example.mealdraftstrio")
        app.launchArguments = ["-SyntheticDraftWalkthrough"]
        addUIInterruptionMonitor(withDescription: "Simulator permissions") { alert in
            for label in ["Allow", "Don’t Allow", "Don't Allow", "OK", "Not Now"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        app.launch()
        func button(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<5 {
                if element.exists && element.isHittable { return }
                app.swipeUp()
            }
        }
        let banner = button("Review meal drafts")
        for _ in 0..<8 {
            if let alert = app.alerts.allElementsBoundByIndex.first, alert.exists {
                let accept = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Tester'")).firstMatch
                if accept.exists { accept.tap() } else if alert.buttons["OK"].exists { alert.buttons["OK"].tap() }
            }
            if banner.waitForExistence(timeout: 3), banner.isHittable, !app.alerts.firstMatch.exists { break }
            app.tap()
        }
        try capture("01-home")
        XCTAssertTrue(banner.waitForExistence(timeout: 20))
        banner.tap()
        try capture("02-inbox")
        button("Rice bowl").tap()
        try capture("03-review")
        let protein = app.textFields["Protein"]
        reveal(protein)
        protein.tap()
        protein.typeText("7")
        app.swipeUp()
        let details = button("Assumptions and sources")
        reveal(details)
        if details.exists && details.isHittable { details.tap() }
        let reviewed = app.switches.firstMatch
        reveal(reviewed)
        try capture("04-corrected")
        reviewed.tap()
        let save = button("Save meal")
        reveal(save)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let other = button("Fruit cup")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        other.tap()
        let discard = button("Dismiss draft")
        reveal(discard)
        discard.tap()
        XCTAssertTrue(app.staticTexts["No meals to review"].waitForExistence(timeout: 10))
        try capture("05-resolved")
        app.buttons["Done"].tap()
        app.tabBars.buttons["History"].tap()
        app.buttons["Meals"].tap()
        try capture("06-history")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Rice bowl'")).firstMatch.exists)
        let historyNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Rice bowl'")).firstMatch
        historyNote.press(forDuration: 1)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.staticTexts["Protein"].waitForExistence(timeout: 5))
        try capture("07-history-editor")
        app.buttons["Cancel"].tap()
        app.tabBars.buttons["Settings"].tap()
        let services = button("Services")
        reveal(services)
        services.tap()
        button("Meal drafts").tap()
        try capture("08-connection")
    }
}
