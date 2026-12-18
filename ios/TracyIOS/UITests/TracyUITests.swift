import XCTest

class TracyUIFixture: XCTestCase {
    // Each scenario calls launch(), which replaces any existing app instance.
    // Do not add deferred terminate() cleanup: after accessibility audits,
    // XCTest can retain a stale PID and fail an otherwise successful test.
    // Explicit termination remains only where relaunch/persistence is tested.
    var testArguments: [String] {
        [
            "--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
        ]
    }

    // Background the previous fixture before launch() replaces it. Terminating
    // a foreground app can stall while SpringBoard detaches its AX session.
    // Persistence checks also require an observed process exit before relaunch.
    @MainActor
    func launch(_ app: XCUIApplication, restarting: Bool = false) {
        // SpringBoard can report foreground while XCTest still considers
        // Tracy active. Ask for Home and wait for the target's state update
        // before launch() tries to terminate the previous fixture.
        if app.state == .runningForeground {
            XCUIDevice.shared.press(.home)
        }
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.activate()
        XCTAssertTrue(home.wait(for: .runningForeground, timeout: 15))
        let inactive: [XCUIApplication.State] = [.runningBackground, .runningBackgroundSuspended, .notRunning]
        if !inactive.contains(app.state) {
            // Passing the app as the predicate object asks XCTest to capture
            // its entire hierarchy for each pending state check.
            let predicate = NSPredicate(format: "target.state IN %@", inactive.map(\.rawValue) as NSArray)
            let backgrounded = XCTNSPredicateExpectation(predicate: predicate, object: ["target": app])
            guard XCTWaiter.wait(for: [backgrounded], timeout: 90) == .completed else {
                XCTFail("Tracy did not leave the foreground before launching the next fixture (state \(app.state)).")
                return
            }
        }
        if restarting {
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
        }
        app.launch()
    }
}

final class TracyUITests: TracyUIFixture {
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) -> Bool {
        if element.waitForExistence(timeout: 3) && element.isHittable { return true }
        // Enumerate existing lists once instead of resolving firstMatch for a
        // split-column identifier absent on compact Duo. Missing firstMatch
        // queries have stalled XCTest's AX service for minutes on CI.
        let lists = app.collectionViews.allElementsBoundByIndex
        let surfaces = lists.isEmpty ? [app] : lists
        for surface in surfaces {
            for scrollToTop in [towardTop, !towardTop] {
                for _ in 0..<8 {
                    if element.exists && element.isHittable { return true }
                    if scrollToTop { surface.swipeDown() } else { surface.swipeUp() }
                }
            }
        }
        return element.exists && element.isHittable
    }

    @MainActor
    func testExpiredAuthenticationIsVisibleAcrossTabs() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-expired-auth"]
        launch(app)
        XCTAssertTrue(app.buttons["Sign in"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Sign in again to sync"].exists)
        let tabs = app.buttons.matching(identifier: "Settings").allElementsBoundByIndex
        guard let settings = tabs.first(where: { $0.isHittable }) else {
            XCTFail("No visible Settings navigation button")
            return
        }
        settings.tap()
        XCTAssertTrue(app.buttons["appearancePicker"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Sign in"].isHittable)
        XCTAssertTrue(self.reveal(app.buttons["Sync now"], in: app))
    }

    @MainActor
    func testEmptyDayHierarchy() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-empty-day"]
        launch(app)
        XCTAssertTrue(self.reveal(app.staticTexts["No entries yet"], in: app))
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check in now")
        XCTAssertFalse(app.buttons["undoCheckout"].exists)
    }

    @MainActor
    func testCompletedDayHierarchy() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-completed-day"]
        launch(app)
        XCTAssertTrue(app.staticTexts["workingStatus"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["heroBreaks"].label.contains("0h 30m"))
        XCTAssertTrue(self.reveal(app.staticTexts["Goal exceeded by 1h 0m"], in: app))
        for _ in 0..<5 {
            if app.buttons["undoCheckout"].isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.buttons["undoCheckout"].isHittable)
        XCTAssertEqual(app.buttons["quickAction"].label, "Check in again")
    }

    @MainActor
    func testMonthForecastAppearsOnlyForMonth() {
        let app = XCUIApplication()
        app.launchArguments = testArguments
        launch(app)
        XCTAssertTrue(app.buttons["Statistics"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["Statistics"].firstMatch.tap()
        let forecast = app.staticTexts["monthForecastTotal"]
        XCTAssertTrue(app.staticTexts["statisticsBillable"].waitForExistence(timeout: 10))
        XCTAssertFalse(forecast.exists)
        app.buttons["Month"].tap()
        XCTAssertTrue(self.reveal(forecast, in: app))
        XCTAssertTrue(app.staticTexts["Projected balance"].exists)
        XCTAssertTrue(self.reveal(app.buttons["Year"], in: app))
        app.buttons["Year"].tap()
        XCTAssertTrue(forecast.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["statisticsBillable"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testOfflineEntryAndReviewNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        let form = app.collectionViews["entryForm"]
        XCTAssertTrue(form.waitForExistence(timeout: 15))
        // Query only concrete text-input types inside the editor. A whole-app
        // .any.firstMatch query for an offscreen Notes row hung XCTest's
        // snapshot evaluator on iPad CI. Enumerating typed snapshots also
        // handles SwiftUI exposing this multiline field as TextView.
        func visibleNotes() -> XCUIElement? {
            (form.textFields.allElementsBoundByIndex + form.textViews.allElementsBoundByIndex)
                .first { $0.identifier == "entryNotes" && $0.isHittable }
        }
        var notesField = visibleNotes()
        for _ in 0..<6 {
            if notesField != nil { break }
            form.swipeUp()
            notesField = visibleNotes()
        }
        let notes = try XCTUnwrap(notesField, "Notes control did not become visible inside the editor")
        notes.tap()
        notes.typeText("Offline project notes")
        let hideKeyboard = app.buttons["hideNotesKeyboard"]
        XCTAssertTrue(hideKeyboard.waitForExistence(timeout: 5))
        hideKeyboard.tap()
        XCTAssertTrue(hideKeyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let draft = try XCTUnwrap(visibleNotes(), "Notes should stay visible after hiding the keyboard")
        XCTAssertTrue((draft.value as? String)?.contains("Offline project notes") == true)
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(form.waitForNonExistence(timeout: 10))
        XCTAssertTrue(self.reveal(app.staticTexts["Offline project notes"], in: app))
        for _ in 0..<6 {
            if app.staticTexts["1 day waiting to sync"].exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["1 day waiting to sync"].exists)
        launch(app, restarting: true)
        XCTAssertTrue(self.reveal(app.staticTexts["Offline project notes"], in: app))
        for _ in 0..<6 {
            if app.staticTexts["1 day waiting to sync"].exists { break }
            app.swipeUp()
        }
        XCTAssertTrue(app.staticTexts["1 day waiting to sync"].exists)
        app.buttons["Recent Days"].firstMatch.tap()
        XCTAssertTrue(app.switches["Needs attention only"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testResumeAndUndoCheckout() {
        let app = XCUIApplication()
        app.launchArguments = testArguments
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["heroBreaks"].label.contains("breaks deducted"))
        app.buttons["quickAction"].tap()
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check in again")
        let primary = app.buttons["quickAction"].frame
        let options = app.buttons["sessionActionOptions"].frame
        XCTAssertEqual(primary.height, options.height, accuracy: 1)
        XCTAssertLessThanOrEqual(abs(primary.maxX - options.minX), 2)
        app.buttons["sessionActionOptions"].tap()
        XCTAssertTrue(app.buttons["saveSessionAction"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(self.reveal(app.buttons["undoCheckout"], in: app))
        app.buttons["undoCheckout"].tap()
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        XCTAssertTrue(app.staticTexts["heroBillable"].exists)
    }

    @MainActor
    func testBreakRemovalPersistsAndSupportsSwipeAndZero() {
        let app = XCUIApplication()
        app.launchArguments = testArguments
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        func relaunchPersistedEntry() {
            XCTAssertTrue(app.buttons["saveEntry"].waitForNonExistence(timeout: 10))
            launch(app, restarting: true)
            XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        }
        XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        app.buttons["quickAction"].tap()
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        let form = app.collectionViews["entryForm"]
        func reveal(_ element: XCUIElement) {
            for _ in 0..<8 {
                if element.exists && element.isHittable { return }
                form.swipeUp()
            }
            XCTAssertTrue(element.isHittable)
        }
        let remove = form.buttons["removeBreak1"]
        reveal(remove)
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(self.reveal(app.staticTexts["heroBreaks"], in: app, towardTop: true))
        XCTAssertEqual(app.staticTexts["heroBreaks"].label, "0h 0m breaks deducted")
        relaunchPersistedEntry()
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        let add = form.buttons["Add break"]
        reveal(add)
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        add.tap()
        reveal(add)
        add.tap()
        let secondBreak = form.buttons["removeBreak2"]
        reveal(secondBreak)
        let secondRow = form.cells.containing(.button, identifier: "removeBreak2").firstMatch
        // The nested Remove button is narrow. Swiping it can trigger auto-scroll
        // and hit the picker instead. Drag across the row's empty trailing area,
        // level with Remove, without crossing the picker or stepper.
        let y = (secondBreak.frame.midY - secondRow.frame.minY) / secondRow.frame.height
        let start = secondRow.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: y))
        let end = secondRow.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: y))
        XCTAssertTrue(form.frame.contains(start.screenPoint))
        XCTAssertTrue(form.frame.contains(end.screenPoint))
        start.press(forDuration: 0.05, thenDragTo: end)
        // A native full swipe may commit immediately; otherwise confirm Delete.
        if !secondBreak.waitForNonExistence(timeout: 3) {
            let delete = app.buttons["Delete"]
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            delete.tap()
        }
        XCTAssertTrue(secondBreak.waitForNonExistence(timeout: 5))
        let duration = form.steppers["breakDuration1"]
        reveal(duration)
        XCTAssertEqual(duration.value as? String, "30 minutes")
        // Send the same taps in batches. Each separate XCTest query resolves
        // the whole form, takes a snapshot and waits for the UI to settle.
        let decrement = duration.buttons["breakDuration1-Decrement"]
        for remaining in [20, 10] {
            decrement.tap(withNumberOfTaps: 10, numberOfTouches: 1)
            XCTAssertEqual(duration.value as? String, "\(remaining) minutes")
        }
        decrement.tap(withNumberOfTaps: 10, numberOfTouches: 1)
        XCTAssertTrue(app.buttons["Remove break"].waitForExistence(timeout: 3))
        let popover = app.popovers.containing(.button, identifier: "Remove break").firstMatch
        if popover.exists {
            // iPad confirmation dialogs dismiss outside their popover. Never
            // choose the editor's unrelated Cancel button by global query order.
            let outside = app.buttons["saveEntry"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            XCTAssertFalse(popover.frame.contains(outside.screenPoint))
            outside.tap()
        } else {
            let cancel = app.sheets.containing(.button, identifier: "Remove break").buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
        }
        XCTAssertTrue(app.buttons["Remove break"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["saveEntry"].exists)
        reveal(duration)
        XCTAssertEqual(duration.value as? String, "1 minutes")
        duration.buttons["breakDuration1-Decrement"].tap()
        XCTAssertTrue(app.buttons["Remove break"].waitForExistence(timeout: 5))
        app.buttons["Remove break"].tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(self.reveal(app.staticTexts["heroBreaks"], in: app, towardTop: true))
        XCTAssertEqual(app.staticTexts["heroBreaks"].label, "0h 0m breaks deducted")
        relaunchPersistedEntry()
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        reveal(add)
        XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testProjectBookingPersistsAndProjectArchiveRestores() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        let form = app.collectionViews["entryForm"]
        let add = app.buttons["addProjectBooking"]
        for _ in 0..<8 {
            if add.exists && add.isHittable { break }
            form.swipeUp()
        }
        add.tap()
        XCTAssertTrue(app.textFields["Booking minutes"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Booking minutes"].value as? String, "120")
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.buttons["saveEntry"].waitForNonExistence(timeout: 10))
        launch(app, restarting: true)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        for _ in 0..<8 {
            if app.textFields["Booking minutes"].exists && app.textFields["Booking minutes"].isHittable { break }
            form.swipeUp()
        }
        XCTAssertEqual(app.textFields["Booking minutes"].value as? String, "120")
        app.buttons["saveEntry"].tap()
        app.buttons["Settings"].firstMatch.tap()
        app.buttons["Projects"].tap()
        let archive = app.buttons["projectArchive1"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        archive.tap()
        XCTAssertEqual(archive.label, "Unarchive")
        archive.tap()
        XCTAssertEqual(archive.label, "Archive")
        app.buttons["projectDefault1"].tap()
        XCTAssertTrue(app.staticTexts["Default project"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testVacationFromTodayAndEntryEditor() {
        let app = XCUIApplication()
        app.launchArguments = testArguments
        launch(app)
        // Wait for the loaded Today content before resolving the navigation
        // toolbar as the split view transitions from the launch screen.
        XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        let vacation = app.buttons["manageVacation"]
        XCTAssertTrue(vacation.waitForExistence(timeout: 15))
        XCTAssertTrue(vacation.isHittable)
        vacation.tap()
        XCTAssertTrue(app.buttons["saveVacation"].waitForExistence(timeout: 10))
        app.buttons["saveVacation"].tap()
        XCTAssertTrue(app.staticTexts["Vacation day"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Daily goal paused"].exists)
        XCTAssertFalse(app.buttons["quickAction"].exists)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        XCTAssertTrue(app.buttons["entryVacation"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["entryVacation"].label, "Manage vacation")
        XCTAssertFalse(app.staticTexts["Saved on this device first"].exists)
        app.buttons["entryVacation"].tap()
        XCTAssertTrue(app.buttons["saveVacation"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testNotificationOpensCheckoutCorrection() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-notification-checkout"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(app.buttons["applyActualCheckout"].waitForExistence(timeout: 15))
        app.buttons["applyActualCheckout"].tap()
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(self.reveal(app.buttons["undoCheckout"], in: app))
    }

    @MainActor
    private func assertVisibleProjects(_ names: Set<String>, in app: XCUIApplication) throws {
        let lists = app.collectionViews.allElementsBoundByIndex
        let details = lists.first { $0.identifier == "todayDetails" } ?? lists.first ?? app
        var missing = names
        for step in 0...8 {
            // Virtualized session labels are absent until scrolled into view.
            // Only request hit testing for labels in the current snapshot.
            func inspect(_ node: any XCUIElementSnapshot) {
                if node.elementType == .staticText, missing.contains(node.label),
                   details.staticTexts[node.label].isHittable {
                    missing.remove(node.label)
                }
                for child in node.children { inspect(child) }
            }
            try inspect(details.snapshot())
            if missing.isEmpty { return }
            if step < 8 { details.swipeUp() }
        }
        XCTFail("Missing visible project sessions: \(missing.sorted())")
    }

    @MainActor
    func testProjectSessionCheckInOptionsAndEditor() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects", "--ui-sessions"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(self.reveal(app.buttons["sessionActionOptions"], in: app))
        app.buttons["sessionActionOptions"].tap()
        XCTAssertTrue(app.buttons["saveSessionAction"].waitForExistence(timeout: 10))
        app.buttons["sessionProject"].tap()
        app.buttons["Project Y"].tap()
        app.buttons["saveSessionAction"].tap()
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check out now")
        try assertVisibleProjects(["Project Y"], in: app)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        XCTAssertTrue(app.staticTexts["Session 1"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["saveEntry"].exists)
        let remove = app.buttons["removeSession1"]
        for _ in 0..<6 {
            if remove.exists && remove.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        XCTAssertTrue(app.staticTexts["Session 1"].waitForNonExistence(timeout: 5))
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(self.reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check in now")
    }

    @MainActor
    func testSwitchProjectFromCheckoutMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        let options = app.buttons["sessionActionOptions"]
        XCTAssertTrue(reveal(options, in: app))
        options.tap()
        let switchProject = app.buttons["Switch project"]
        XCTAssertTrue(switchProject.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Check out at a different time"].exists)
        XCTAssertFalse(app.buttons["saveSessionAction"].exists)
        switchProject.tap()
        let save = app.buttons["saveSessionAction"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sessionProject"].label.contains("Project Y"))
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check out now")
        try assertVisibleProjects(["Project X", "Project Y"], in: app)
    }

    @MainActor
    func testPrependBeforeRunningProject() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        let options = app.buttons["sessionActionOptions"]
        XCTAssertTrue(reveal(options, in: app))
        options.tap()
        let prepend = app.buttons["Prepend time"]
        XCTAssertTrue(prepend.waitForExistence(timeout: 5))
        prepend.tap()
        let preview = app.staticTexts["prependPreview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "08:00 – 08:30")
        XCTAssertTrue(app.buttons["sessionProject"].label.contains("Project Y"))
        app.buttons["saveSessionAction"].tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 10))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check out now")
        try assertVisibleProjects(["Project Y", "Project X"], in: app)
    }

    @MainActor
    func testCheckoutAndReviewProjectTotalsAfterRelaunch() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        let options = app.buttons["sessionActionOptions"]
        let save = app.buttons["saveSessionAction"]
        func selectOption(_ title: String) {
            XCTAssertTrue(reveal(options, in: app))
            options.tap()
            let action = app.buttons[title]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            action.tap()
            XCTAssertTrue(save.waitForExistence(timeout: 5))
            save.tap()
            XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        }
        selectOption("Prepend time")
        selectOption("Check out at a different time")
        launch(app, restarting: true)
        XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        // 08:00–08:30 Y, 08:30–18:00 X less the 30-minute automatic break.
        let lists = app.collectionViews.allElementsBoundByIndex
        let details = try XCTUnwrap(lists.first { $0.identifier == "todayDetails" } ?? lists.first)
        // On compact Duo a full swipe to Quick Action can leave the disclosure
        // under the navigation bar. Tapping there scrolls back to the date.
        // Bring the disclosure and the two rows below it into the same viewport.
        let disclosure = details.buttons["projectTimeBreakdown"]
        let viewport = details.frame
        let top = viewport.minY + 120
        let bottom = viewport.maxY - 220
        for _ in 0..<8 {
            let frame = disclosure.exists ? disclosure.frame : nil
            if let frame, frame.minY >= top, frame.maxY <= bottom, disclosure.isHittable { break }
            let up = (frame?.minY ?? bottom) >= top
            let start = details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.65 : 0.4))
            let end = details.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.4 : 0.65))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(disclosure.isHittable)
        XCTAssertGreaterThanOrEqual(disclosure.frame.minY, top)
        XCTAssertLessThanOrEqual(disclosure.frame.maxY, bottom)
        disclosure.tap()
        func projectRows() throws -> [[String]] {
            func values(_ node: any XCUIElementSnapshot) -> [String] {
                let text = [node.label, node.value as? String ?? ""]
                return text + node.children.flatMap { values($0) }
            }
            func rows(_ node: any XCUIElementSnapshot) -> [[String]] {
                if node.elementType == .cell { return [values(node)] }
                return node.children.flatMap { rows($0) }
            }
            return rows(try details.snapshot())
        }
        let rows = try projectRows()
        for (project, duration) in [("Project X", "9h 0m"), ("Project Y", "0h 30m")] {
            XCTAssertTrue(rows.contains { $0.contains(project) && $0.contains(duration) },
                          "Expected \(project) with \(duration) in \(rows)")
        }
        disclosure.tap()
        XCTAssertTrue(disclosure.isHittable)
        let collapsedRows = try projectRows()
        XCTAssertFalse(collapsedRows.contains { $0.contains("Project X") && $0.contains("9h 0m") })
        XCTAssertFalse(collapsedRows.contains { $0.contains("Project Y") && $0.contains("0h 30m") })
        XCTAssertTrue(reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check in again")
    }

    @MainActor
    private func revealEditorButton(_ identifier: String, in app: XCUIApplication) throws -> XCUIElement {
        let form = app.collectionViews["entryForm"]
        XCTAssertTrue(form.waitForExistence(timeout: 10))
        let button = form.buttons[identifier]
        // A fast swipe can leave the row behind the sheet toolbar on iPad,
        // where XCTest still considers it hittable. Scroll only the editor.
        let top = app.buttons["saveEntry"].frame.maxY + 12
        let bottom = form.frame.maxY - 12
        var visibleButton: XCUIElement?
        for attempt in 0...8 {
            let frame = button.exists ? button.frame : nil
            if let frame, frame.minY >= top, frame.maxY <= bottom, button.isHittable {
                visibleButton = button
                break
            }
            if attempt == 8 { break }
            let up = (frame?.minY ?? bottom) >= top
            let from = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.7 : 0.4))
            let to = form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.4 : 0.7))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        return try XCTUnwrap(visibleButton, "Could not fully reveal \(identifier) inside the entry editor.")
    }

    @MainActor
    func testAddSessionAfterManuallyEnteredRange() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects", "--ui-completed-day"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        let addSession = try revealEditorButton("addSession", in: app)
        XCTAssertTrue(addSession.isEnabled)
        addSession.tap()
        let project = try revealEditorButton("sessionProject2", in: app)
        XCTAssertTrue(project.label.contains("Project Y"))
        app.buttons["saveEntry"].tap()
        XCTAssertTrue(app.collectionViews["entryForm"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(reveal(app.buttons["quickAction"], in: app))
        XCTAssertEqual(app.buttons["quickAction"].label, "Check out now")
    }

    @MainActor
    func testAddProjectSessionFromEntryEditor() throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-projects", "--ui-closed-sessions"]
        app.launchEnvironment["TRACY_UI_JOURNAL"] = UUID().uuidString
        launch(app)
        XCTAssertTrue(self.reveal(app.buttons["editToday"], in: app))
        app.buttons["editToday"].tap()
        XCTAssertTrue(app.staticTexts["Session 1"].waitForExistence(timeout: 10))

        let addSession = try revealEditorButton("addSession", in: app)
        XCTAssertTrue(addSession.isEnabled)
        addSession.tap()
        let secondProject = try revealEditorButton("sessionProject2", in: app)
        XCTAssertTrue(app.staticTexts["Session 2"].waitForExistence(timeout: 5))
        XCTAssertTrue(secondProject.label.contains("Project Y"))
    }

    @MainActor
    func testAppearanceAndAccessibility() throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        launch(app)
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["appearancePicker"].waitForExistence(timeout: 3))
        app.buttons["appearancePicker"].tap()
        app.buttons["Dark"].tap()
        XCTAssertTrue(app.staticTexts["Dark"].exists)
    }
}
