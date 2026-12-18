import XCTest

final class TracyAccessibilityTests: TracyUIFixture {
    @MainActor
    func testTodayLargeTextLayout() throws {
        try verifyTodayLayout(appearance: "dark", largeText: true)
    }

    @MainActor
    func testTodayLightContrast() throws {
        try auditToday(appearance: "light", category: .contrast, name: "Contrast")
    }

    @MainActor
    func testTodayLightHitRegions() throws {
        try auditToday(appearance: "light", category: .hitRegion, name: "HitRegions")
    }

    @MainActor
    func testTodayLightDescriptions() throws {
        try auditToday(appearance: "light", category: .sufficientElementDescription, name: "Descriptions")
    }

    @MainActor
    func testTodayLightClipping() throws {
        try verifyTodayLayout(appearance: "light")
    }

    @MainActor
    func testTodayLightTraits() throws {
        try auditToday(appearance: "light", category: .trait, name: "Traits")
    }

    @MainActor
    func testTodayDarkContrast() throws {
        try auditToday(appearance: "dark", category: .contrast, name: "Contrast")
    }

    @MainActor
    func testContrastAuditRejectsVisibleLowContrast() throws {
        let options = XCTExpectedFailure.Options()
        options.issueMatcher = { issue in
            issue.compactDescription.contains("Visible contrast failure")
                && issue.compactDescription.contains("Deliberately low contrast")
        }
        try XCTExpectFailure("Visible low-contrast text must still fail the viewport audit", options: options) {
            try auditToday(appearance: "light", category: .contrast, name: "NegativeControl", negativeControl: true)
        }
    }

    @MainActor
    func testTodayDarkHitRegions() throws {
        try auditToday(appearance: "dark", category: .hitRegion, name: "HitRegions")
    }

    @MainActor
    func testTodayDarkDescriptions() throws {
        try auditToday(appearance: "dark", category: .sufficientElementDescription, name: "Descriptions")
    }

    @MainActor
    func testTodayDarkClipping() throws {
        try verifyTodayLayout(appearance: "dark")
    }

    @MainActor
    func testTodayDarkTraits() throws {
        try auditToday(appearance: "dark", category: .trait, name: "Traits")
    }

    @MainActor
    func testClippingMeasurementRejectsTruncation() {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-layout-checks", "--ui-clipping-negative-control"]
        launch(app)
        let text = app.descendants(matching: .any).matching(identifier: "layout.negative").firstMatch
        guard text.waitForExistence(timeout: 15) else {
            XCTFail("Missing clipping negative control. \(app.debugDescription)")
            return
        }
        // Resolve the settled accessibility snapshot directly, as the positive
        // layout checks do. A predicate expectation adds a five-second wall
        // deadline around a remote query that can itself take that long on CI.
        // Pending, missing, and fits values must all fail this negative control.
        let measurement = text.value as? String
        XCTAssertTrue(
            measurement?.hasPrefix("clipped:") == true,
            "Expected truncated text; measured \(measurement ?? "missing"). \(text.debugDescription)"
        )
    }

    @MainActor
    private func verifyTodayLayout(appearance: String, largeText: Bool = false) throws {
        let app = XCUIApplication()
        app.launchArguments = testArguments + ["--ui-layout-checks", "-appearance", appearance]
        if largeText { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        launch(app)
        // Use the ordinary status label to wait for Today. A whole-tree query
        // for the custom layout probe can stall the accessibility service.
        // The snapshot below still requires heroBillable and all 11 other probes.
        XCTAssertTrue(app.staticTexts["workingStatus"].waitForExistence(timeout: 15))
        // Read each viewport once. Repeating whole-app queries for every label
        // can stall the simulator's accessibility service midway through a page.
        var remaining: Set<String> = [
            "layout.date", "heroBillable", "layout.headline", "heroBreaks", "quickAction", "layout.section",
            "layout.label.Check-in", "layout.value.Check-in", "layout.label.Check-out", "layout.value.Check-out",
            "editToday", "layout.review",
        ]
        func checkLabels(_ element: any XCUIElementSnapshot) {
            if remaining.remove(element.identifier) != nil {
                XCTAssertEqual(element.value as? String, "fits", "Layout measurement for \(element.identifier)")
            }
            for child in element.children { checkLabels(child) }
        }
        try checkLabels(app.snapshot())
        for _ in 0..<6 where !remaining.isEmpty {
            app.swipeUp()
            try checkLabels(app.snapshot())
        }
        XCTAssertTrue(remaining.isEmpty, "Missing measured labels: \(remaining.sorted())")
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Today-layout-\(appearance)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    private func auditToday(appearance: String, category: XCUIAccessibilityAuditType, name: String, negativeControl: Bool = false) throws {
        let app = XCUIApplication()
        // Launch directly in the audited appearance, without a live scheme transition.
        app.launchArguments = testArguments + ["-appearance", appearance]
        if negativeControl { app.launchArguments.append("--ui-contrast-negative-control") }
        launch(app)
        XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
        // Application screenshots resolve an accessibility snapshot. After an audit the
        // hosted iPad service can stop answering those queries. Screen capture does not
        // query the app hierarchy; collect evidence before handing control to the audit.
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "Today-\(appearance)-\(name)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        if category == .contrast {
            try auditVisibleContrast(app)
        } else {
            try app.performAccessibilityAudit(for: category) { issue in
                print("Accessibility audit: \(issue.detailedDescription)")
                return false
            }
        }
    }

    @MainActor
    private func auditVisibleContrast(_ app: XCUIApplication) throws {
        // Apple's contrast audit also samples text underneath floating system bars.
        // Defer only occluded findings; each must pass again fully onscreen. Visible
        // failures fail immediately. Never query the hierarchy inside the callback.
        var verified = Set<String>()
        var pending = Set<String>()
        var gestures: [(String, Bool)] = []
        func key(_ element: any XCUIElementSnapshot) -> String {
            // Repeated values elsewhere on the page must not validate one another.
            "\(element.elementType.rawValue)|\(element.identifier)|\(element.label)|\(Int(element.frame.minX.rounded()))|\(Int(element.frame.width.rounded()))"
        }
        for viewport in 0..<12 {
            var findings: [XCUIAccessibilityAuditIssue] = []
            try app.performAccessibilityAudit(for: .contrast) { issue in
                findings.append(issue)
                return true // Process every finding below, outside the audit service callback.
            }
            // Resolve the hierarchy once, including split columns only when
            // present. Missing column queries can stall compact simulators.
            let screen = try app.snapshot()
            let bounds = screen.frame
            var elements: [any XCUIElementSnapshot] = []
            func collect(_ node: any XCUIElementSnapshot) {
                elements.append(node)
                for child in node.children { collect(child) }
            }
            collect(screen)
            let summary = elements.first { $0.identifier == "todaySummary" }
            let details = elements.first { $0.identifier == "todayDetails" }
            let topBars = elements.filter { $0.elementType == .navigationBar }.map { element in
                var frame = element.frame
                // UIKit reports the split detail bar across the entire iPad window.
                // Constrain it to the content column it actually decorates.
                let column = element.identifier == "Day details" ? details
                    : element.identifier == "Today" ? summary : nil
                if let column {
                    frame.origin.x = column.frame.minX
                    frame.size.width = column.frame.width
                }
                if element.identifier == "Day details", let sidebar = summary, sidebar.frame.width < bounds.width * 0.8 {
                    // In portrait iPad the sidebar overlays the full-width
                    // detail navigation stack, including its reported bar.
                    let visibleMinX = max(frame.minX, sidebar.frame.maxX)
                    frame = CGRect(x: visibleMinX, y: frame.minY,
                                   width: max(0, frame.maxX - visibleMinX), height: frame.height)
                }
                return frame.width > frame.height
                    ? CGRect(x: frame.minX, y: bounds.minY, width: frame.width, height: frame.maxY - bounds.minY)
                    : frame
            }
            let bottomBars = elements.filter { $0.elementType == .tabBar }.map { element in
                let frame = element.frame
                guard frame.width > frame.height else { return frame }
                // iPad places its horizontal tab bar at the top; Duo can use a
                // vertical bar. Only extend toward the nearest screen edge.
                return frame.midY < bounds.midY
                    ? CGRect(x: frame.minX, y: bounds.minY, width: frame.width, height: frame.maxY - bounds.minY)
                    : CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bounds.maxY - frame.minY)
            }
            let bars = topBars + bottomBars
            func unobscured(_ element: any XCUIElementSnapshot) -> Bool {
                let frame = element.frame
                return !frame.isEmpty && bounds.contains(frame)
                    && !bars.contains { $0.intersects(frame) }
            }
            print("Contrast viewport bounds: \(bounds); navigation: \(topBars); tabs: \(bottomBars)")
            var failing = Set<String>()
            for issue in findings {
                guard let reported = issue.element else {
                    XCTFail("Unresolved contrast finding: \(issue.detailedDescription)")
                    return
                }
                let element = try reported.snapshot()
                let identity = key(element)
                print("Contrast finding: \(identity); frame: \(element.frame)")
                failing.insert(identity)
                if unobscured(element) {
                    XCTFail("Visible contrast failure for \(identity): \(issue.detailedDescription)")
                    return
                }
                pending.insert(identity)
            }
            // The audit can identify a containing button instead of its text label.
            // Resolve and verify the same element type; a child label cannot clear it.
            let candidates = elements.filter { $0.elementType == .staticText || $0.elementType == .button }
            for element in candidates where unobscured(element) {
                let identity = key(element)
                if !failing.contains(identity) { verified.insert(identity) }
            }
            pending.subtract(verified)
            if pending.isEmpty { return }
            let identity = pending.sorted()[0]
            guard let target = candidates.first(where: { key($0) == identity }) else {
                XCTFail("Cannot reveal deferred contrast finding: \(identity)")
                return
            }
            let surfaceID = details?.frame.intersects(target.frame) == true ? "todayDetails"
                : summary != nil ? "todaySummary" : ""
            gestures.append((surfaceID, target.frame.midY > bounds.midY))
            // A second audit in one automation session can time out in Apple's
            // service. Recreate the same deterministic fixture and replay scrolling.
            launch(app, restarting: true)
            XCTAssertTrue(app.staticTexts["heroBillable"].waitForExistence(timeout: 15))
            for (identifier, upward) in gestures {
                let surface = identifier.isEmpty ? app : app.collectionViews[identifier]
                let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                let end = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                if upward { start.press(forDuration: 0.05, thenDragTo: end) }
                else { end.press(forDuration: 0.05, thenDragTo: start) }
            }
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = "Contrast-revealed-viewport-\(viewport)"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
        XCTFail("Contrast findings never verified fully onscreen: \(pending.sorted())")
    }
}
