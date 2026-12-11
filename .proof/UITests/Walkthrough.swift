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
                if element.exists && element.isHittable && element.frame.maxY <= app.frame.height - 24 { return }
                if element.exists && element.frame.midY < 90 { app.swipeDown() } else { app.swipeUp() }
            }
        }
        func tap(_ element: XCUIElement, _ action: String, horizontalOffset: CGFloat? = nil) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), action)
            let area = app.frame
            let target = element.frame
            let beat: [String: Any] = [
                "time": Date().timeIntervalSince1970, "caption": action,
                "x": (target.minX + target.width * (horizontalOffset ?? 0.5)) / area.width, "y": target.midY / area.height
            ]
            if let data = try? JSONSerialization.data(withJSONObject: beat) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("per85-taps.jsonl")
                if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
                if let output = try? FileHandle(forWritingTo: url) {
                    _ = try? output.seekToEnd()
                    try? output.write(contentsOf: data + Data([10]))
                    try? output.close()
                }
            }
            if let horizontalOffset {
                element.coordinate(withNormalizedOffset: CGVector(dx: horizontalOffset, dy: 0.5)).tap()
            } else {
                element.tap()
            }
            Thread.sleep(forTimeInterval: 0.55)
        }
        func tab(_ label: String, index: Int) -> XCUIElement {
            let named = app.tabBars.buttons[label]
            return named.exists ? named : app.tabBars.buttons.element(boundBy: index)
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
        tap(banner, "Open the meal drafts")
        try capture("02-inbox")
        tap(button("Original Cheerios"), "Review the cereal estimate")
        try capture("03-review")
        let protein = app.textFields["Protein"]
        reveal(protein)
        tap(protein, "Correct the unknown protein total")
        protein.typeText("5")
        XCTAssertEqual(protein.value as? String, "5")
        try capture("04-entered-totals")
        if app.keyboards.firstMatch.exists, app.buttons["Dismiss keyboard"].isHittable {
            tap(app.buttons["Dismiss keyboard"], "Finish editing the totals")
        }
        app.swipeUp()
        let details = button("Assumptions and sources")
        reveal(details)
        tap(details, "Check the assumptions and label")
        let review = button("Review totals")
        reveal(review)
        XCTAssertTrue(review.isEnabled)
        try capture("04-corrected")
        tap(review, "Review the corrected totals")
        let summary = app.alerts["Save this meal?"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        let totals = summary.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", "Carbs 29 g", "Protein 5 g", "Fat 2.5 g")).firstMatch
        XCTAssertTrue(totals.exists)
        XCTAssertTrue(totals.label.contains("12:00"))
        try capture("05-confirmation")
        tap(summary.buttons["Keep editing"], "Keep the draft private")
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        tap(review, "Review the meal before saving")
        tap(summary.buttons["Save meal"], "Save one meal to Trio")
        let other = button("Fruit cup")
        XCTAssertTrue(other.waitForExistence(timeout: 10))
        tap(other, "Open the second draft")
        tap(app.buttons["Choose meal time"], "Inspect a draft with an unknown time")
        try capture("05-choose-time")
        tap(app.buttons["Cancel"], "Leave the meal time unknown")
        let discard = button("Dismiss draft")
        reveal(discard)
        tap(discard, "Dismiss the second draft")
        XCTAssertTrue(app.staticTexts["No meals to review"].waitForExistence(timeout: 10))
        try capture("05-resolved")
        tap(app.buttons["Done"], "Return to Home")
        tap(tab("History", index: 1), "Open native History")
        tap(app.buttons["Meals"], "See the saved meal")
        try capture("06-history")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Original Cheerios'")).firstMatch.exists)
        let historyNote = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Original Cheerios'")).firstMatch
        historyNote.press(forDuration: 1)
        tap(app.buttons["Edit"], "Open the native meal editor")
        XCTAssertTrue(app.staticTexts["Protein"].waitForExistence(timeout: 5))
        for grams in ["29", "5", "2.5"] {
            let field = app.textFields.matching(NSPredicate(format: "value == %@", grams)).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "Editable saved total: " + grams)
        }
        try capture("07-history-editor")
        tap(app.buttons["Cancel"], "Close the editor")
        tap(tab("Settings", index: 4), "Open Settings")
        let services = button("Services")
        reveal(services)
        tap(services, "Open Services")
        try capture("08-services")
        tap(button("Meal drafts"), "View the private dashboard connection")
        try capture("08-connection")
        tap(app.buttons["Disconnect"], "Disconnect the private dashboard")
        try capture("09-disconnected")
    }
}
