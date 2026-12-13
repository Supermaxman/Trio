import XCTest

final class Walkthrough: XCTestCase {
    @MainActor func capture(_ name: String) throws {
        let image = XCUIScreen.main.screenshot()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("per122-" + name + ".png")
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
        func button(_ text: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
        }
        func reveal(_ element: XCUIElement) {
            for _ in 0..<5 {
                if element.exists && element.isHittable && element.frame.maxY <= app.frame.height - 24 { return }
                if element.exists && element.frame.midY < 90 { app.swipeDown() } else { app.swipeUp() }
            }
        }
        var viewport = CGSize.zero
        func beat(_ action: String, point: CGPoint? = nil) {
            var beat: [String: Any] = ["time": Date().timeIntervalSince1970, "caption": action]
            if let point {
                beat["x"] = point.x / viewport.width
                beat["y"] = point.y / viewport.height
            }
            if let data = try? JSONSerialization.data(withJSONObject: beat) {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("per122-taps.jsonl")
                if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
                if let output = try? FileHandle(forWritingTo: url) {
                    _ = try? output.seekToEnd()
                    try? output.write(contentsOf: data + Data([10]))
                    try? output.close()
                }
            }
        }
        func tap(_ element: XCUIElement, _ action: String, horizontalOffset: CGFloat? = nil) {
            XCTAssertTrue(element.waitForExistence(timeout: 10), action)
            let target = element.frame
            beat(action, point: CGPoint(x: target.minX + target.width * (horizontalOffset ?? 0.5), y: target.midY))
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
        let driver = XCUIApplication()
        let banner = button("Review meal draft")
        let done = app.buttons["Done"]
        let fruit = "Fruit cup"
        let cereal = "Original Cheerios"
        let food = app.textFields["Food"]
        let portion = app.textFields["Portion eaten"]
        let protein = app.textFields["Protein"]
        let hideKeyboard = app.buttons["Dismiss keyboard"]
        var expectedPID: String? = nil
        func confirmProcessAfterNavigation() {
            guard let expected = expectedPID else { return }
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            let actual = processIdentifier()
            XCTAssertEqual(actual, expected, "The URL must open in the same running Trio process")
            print("Foreground URL verified in Trio process " + actual)
            expectedPID = nil
        }
        func processIdentifier() -> String {
            let description = app.debugDescription
            guard let range = description.range(of: "pid: ") else { return "" }
            return String(description[range.upperBound...].prefix(while: { $0.isNumber }))
        }
        func simulator(_ path: String) {
            let url = URL(string: "http://127.0.0.1:37418/" + path)!
            let completion = XCTestExpectation(description: "Simulator delivered " + path)
            URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 100)) { data, response, error in
                XCTAssertNil(error)
                XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertEqual(String(decoding: data ?? Data(), as: UTF8.self), "opened")
                completion.fulfill()
            }.resume()
            XCTAssertEqual(XCTWaiter.wait(for: [completion], timeout: 110), .completed)
        }
        func link(_ label: String, _ caption: String, cold: Bool = false) {
            if cold {
                XCTAssertTrue(driver.wait(for: .runningForeground, timeout: 10))
                tap(driver.buttons[label], caption)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
                handleStartup()
                return
            }
            XCTAssertEqual(app.state, .runningForeground)
            let pid = processIdentifier()
            XCTAssertFalse(pid.isEmpty)
            let path = label == fruit ? "fruit" : label == cereal ? "cereal" : "invalid"
            beat(caption)
            simulator(path)
            // First-use confirmation can lag simctl by several seconds on a busy runner.
            // Later openurl calls can go straight to the destination without an alert.
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let open = system.buttons["Open"].firstMatch
            let deadline = Date().addingTimeInterval(45)
            repeat {
                if open.waitForExistence(timeout: 2) {
                    tap(open, "Confirm Open in Trio")
                    break
                }
                if app.alerts.buttons["Open"].firstMatch.exists {
                    tap(app.alerts.buttons["Open"].firstMatch, "Confirm Open in Trio")
                    break
                }
                let match = app.textFields.matching(NSPredicate(format: "value == %@", label == fruit ? "Melon" : "Cheerios"))
                if match.firstMatch.exists || (done.exists && !food.exists) { break }
            } while Date() < deadline
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            XCTAssertEqual(app.state, .runningForeground)
            expectedPID = pid
        }
        func handleStartup() {
            let tester = app.alerts.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Tester'")).firstMatch
            if tester.waitForExistence(timeout: 75) { tap(tester, "Acknowledge the development build") }
        }
        func launch(_ mode: String? = nil) {
            if let mode {
                // XCTest's launch deadline can expire while the runner is still starting Trio.
                // Wait separately for termination, simulator launch and foreground readiness.
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 30))
                simulator("launch-" + mode)
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 90))
            } else {
                app.launch()
                viewport = app.frame.size
            }
            handleStartup()
            for _ in 0..<5 {
                if let alert = app.alerts.allElementsBoundByIndex.first, alert.exists {
                    let accept = alert.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Tester'")).firstMatch
                    if accept.exists { accept.tap() } else if alert.buttons["OK"].exists { alert.buttons["OK"].tap() }
                }
                if app.tabBars.firstMatch.waitForExistence(timeout: 3), !app.alerts.firstMatch.exists { break }
                app.tap()
            }
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        }
        func check(_ expectedFood: String) {
            let expected = app.textFields.matching(NSPredicate(format: "value == %@", expectedFood)).firstMatch
            XCTAssertTrue(expected.waitForExistence(timeout: 35), expectedFood)
            XCTAssertEqual(food.value as? String, expectedFood)
            XCTAssertTrue(app.navigationBars["Review meal"].waitForExistence(timeout: 5))
            confirmProcessAfterNavigation()
        }
        func failure(_ heading: String, _ shot: String, retry: Bool = false) throws {
            let status = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", heading)).firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 35), heading)
            XCTAssertFalse(food.exists)
            XCTAssertFalse(button("Review totals").exists)
            if retry { XCTAssertTrue(app.buttons["Try again"].isHittable) }
            confirmProcessAfterNavigation()
            try capture(shot)
        }

        launch()
        XCTAssertTrue(button("Review meal drafts").waitForExistence(timeout: 20))
        app.terminate()
        XCTAssertEqual(app.state, .notRunning)
        driver.launch()
        XCTAssertTrue(driver.buttons[fruit].waitForExistence(timeout: 10))
        try capture("00-links")
        link(fruit, "Open the second draft with Trio closed", cold: true)
        check("Melon")
        XCTAssertEqual(portion.value as? String, "1 cup")
        try capture("01-cold-fruit")
        tap(portion, "Correct the portion", horizontalOffset: 0.92)
        portion.typeText(" diced")
        tap(hideKeyboard, "Keep the edit")
        XCTAssertEqual(portion.value as? String, "1 cup diced")
        try capture("02-edited-fruit")
        link(cereal, "Switch meals while Trio is running")
        let loading = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Opening meal draft'")).firstMatch
        if loading.waitForExistence(timeout: 2) { try capture("03-opening") }
        check("Cheerios")
        try capture("04-active-cereal")
        tap(done, "Close without saving")
        tap(tab("History", index: 1), "Go to History")
        link(fruit, "Reopen the fruit cup from History")
        check("Melon")
        XCTAssertEqual(portion.value as? String, "1 cup diced")
        try capture("05-kept-edit")
        link(cereal, "Switch back to cereal in the open review")
        check("Cheerios")
        link(fruit, "Return to the edited fruit in the same sheet")
        check("Melon")
        XCTAssertEqual(portion.value as? String, "1 cup diced")
        tap(done, "Return to History")
        XCTAssertTrue(app.buttons["Meals"].waitForExistence(timeout: 10))

        link(cereal, "Open the cereal for review")
        check("Cheerios")
        reveal(protein)
        tap(protein, "Enter protein from the label")
        protein.typeText("5")
        tap(hideKeyboard, "Keep the total")
        XCTAssertEqual(protein.value as? String, "5")
        let review = button("Review totals")
        reveal(review)
        tap(review, "Review the corrected totals")
        let summary = app.alerts["Save this meal?"]
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertTrue(summary.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", "Carbs 29 g", "Protein 5 g", "Fat 2.5 g")).firstMatch.exists)
        try capture("06-confirm")
        tap(summary.buttons["Keep editing"], "Go back to editing")
        tap(review, "Check the meal once more")
        tap(summary.buttons["Save meal"], "Save the cereal to Trio")
        tap(app.buttons["Meals"], "See the saved meal in History")
        let history = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Original Cheerios'"))
        XCTAssertTrue(history.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(history.count, 1)
        try capture("07-history")
        link(cereal, "Try the saved meal’s old link")
        try failure("Draft no longer pending", "08-resolved")
        tap(done, "Return to the saved meal")
        link("Extra link parameter", "Reject an invalid link")
        try failure("Invalid meal link", "09-invalid")
        tap(done, "Close the link")

        beat("Reopen Trio offline")
        launch("offline")
        link(fruit, "Check the link while offline")
        try failure("Can’t open meal draft", "10-offline", retry: true)
        tap(app.buttons["Try again"], "Retry with the network offline")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
        XCTAssertFalse(food.exists)
        tap(done, "Close the link")
        tap(banner, "Open the private inbox offline")
        tap(button(fruit), "Find the corrected portion")
        check("Melon")
        XCTAssertEqual(portion.value as? String, "1 cup diced")
        try capture("11-offline-edit")
        link("Extra link parameter", "Check an invalid link from the inbox editor")
        try failure("Invalid meal link", "11-inbox-link")
        tap(done, "Close the invalid link")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))

        beat("Reopen without owner access")
        launch("denied")
        link(fruit, "Check access before opening")
        try failure("Can’t open meal draft", "12-denied", retry: true)
        tap(done, "Close the link")
        XCTAssertFalse(banner.exists)

        beat("Reopen with no Home connection")
        launch("disconnected")
        link(fruit, "Try a link before connecting Home")
        try failure("Connect to Home", "13-disconnected")
        tap(done, "Close the connection instructions")

        beat("Restore the test connection")
        launch("online")
        link(fruit, "Reopen the remaining meal")
        check("Melon")
        XCTAssertEqual(portion.value as? String, "1 cup diced")
        let discard = button("Dismiss draft")
        reveal(discard)
        tap(discard, "Dismiss the fruit cup")
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        link(fruit, "Try the dismissed draft’s link")
        try failure("Draft no longer pending", "14-dismissed")
    }
}
