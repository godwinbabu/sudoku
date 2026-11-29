import XCTest

/// Window sizes (CODESPEC 0): the game fits the window on iPhone and iPad, in any orientation the device allows.
extension PureSudokuUITests {
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Launch, play a digit, open the Display sheet, then rotate on iPad; the board stays square and in the column.
    func testGameFitsTheWindowAndRotates() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        firstEmptyCell(in: app).tap()
        app.buttons["number_1"].tap()
        XCTAssertTrue(app.buttons["tool_undo"].isEnabled, "the digit was placed")
        assertBoardFits(app)

        app.buttons["nightButton"].tap()
        XCTAssertTrue(element("nightSheet", in: app).waitForExistence(timeout: 3))
        let sheet = element("nightSheet", in: app)
        sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.0)).withOffset(CGVector(dx: 0, dy: -20)).tap()
        XCTAssertTrue(app.buttons["number_1"].waitForExistence(timeout: 3))

        guard isPad else { return }
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait } // a failure must not leave later tests rotated
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            XCUIDevice.shared.orientation = orientation
            XCTAssertTrue(app.buttons["number_1"].waitForExistence(timeout: 3))
            assertBoardFits(app)
        }
    }

    /// On a wide iPad window, Hush covers the whole window and a tap beside the column wakes it (CODESPEC 3.2).
    func testHushCoversTheWholeWindow() throws {
        try XCTSkipUnless(isPad, "wide windows only")
        XCUIDevice.shared.orientation = .landscapeLeft // an iPad mini in portrait is narrower than the column
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        startLevel("easy", in: app)
        let game = element("gameView", in: app)
        XCTAssertTrue(game.waitForExistence(timeout: 3))
        game.twoFingerTap()
        let hush = element("hushView", in: app)
        XCTAssertTrue(hush.waitForExistence(timeout: 2))
        // The window's left edge is outside the centred column when the window is wider than it.
        let window = app.windows.firstMatch
        try XCTSkipUnless(window.frame.width > 900, "no side strip when the window is not wider than the column")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["tool_notes"].waitForExistence(timeout: 3))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: hush)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 3), .completed, "a tap beside the column wakes Hush")
    }

    /// On a wide iPad window, a two-finger tap beside the column also starts Hush (CODESPEC 3.2).
    func testTwoFingerTapBesideColumnHushes() throws {
        try XCTSkipUnless(isPad, "wide windows only")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(["-uiTestSideProbe"])
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 3))
        let window = app.windows.firstMatch
        try XCTSkipUnless(window.frame.width > 900, "no side strip when the window is not wider than the column")
        let probe = element("sideProbe", in: app)
        XCTAssertTrue(probe.waitForExistence(timeout: 2))
        XCTAssertLessThan(probe.frame.maxX, (window.frame.width - 840) / 2, "the probe sits beside the column")
        probe.twoFingerTap()
        XCTAssertTrue(element("hushView", in: app).waitForExistence(timeout: 2), "a two-finger tap beside the column hushes")
    }

    /// On a wide iPad window, a tap on the dim layer beside the column cancels the confirmation.
    func testConfirmationDimBesideColumnCancels() throws {
        try XCTSkipUnless(isPad, "wide windows only")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp()
        startLevel("easy", in: app)
        let window = app.windows.firstMatch
        try XCTSkipUnless(window.frame.width > 900, "no side strip when the window is not wider than the column")
        app.buttons["moreButton"].tap()
        app.buttons["menu_restart"].tap()
        let dialog = element("confirmDialog", in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 3))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: dialog)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 3), .completed, "a tap beside the column cancels")
    }

    /// In the short-window layout (forced, since a test cannot resize the window) a hint stays reachable by
    /// scrolling the top part, and the keypad does not move (CODESPEC 3.2).
    func testHintStaysReachableInScrollLayout() {
        let app = launchApp(["-uiTestScrollLayout"])
        startLevel("easy", in: app)
        let keypad = app.buttons["number_9"]
        XCTAssertTrue(keypad.waitForExistence(timeout: 3))
        let before = keypad.frame
        app.buttons["tool_hint"].tap()
        XCTAssertTrue(element("hintPanel", in: app).waitForExistence(timeout: 3))
        let next = app.buttons["hint_next"]
        XCTAssertTrue(next.waitForExistence(timeout: 2))
        let edge = (min(app.frame.maxX, app.frame.midX + 360) - 4) / app.frame.width
        for _ in 0..<8 where !next.isHittable {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.55))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.25)))
        }
        XCTAssertTrue(next.isHittable, "the hint's action can be reached")
        XCTAssertEqual(keypad.frame, before, "the keypad stays where it was")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(keypad.frame))
    }

    /// The keypad is in the window, 44 pt tall or more, and no wider than the column.
    private func assertBoardFits(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        let keypad = app.buttons["number_9"].frame
        XCTAssertTrue(window.contains(keypad), "keypad inside the window", file: file, line: line)
        XCTAssertGreaterThanOrEqual(keypad.height, 44, file: file, line: line)
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cell_'"))
        let first = cells.element(boundBy: 0).frame, last = cells.element(boundBy: 80).frame
        let side = last.maxX - first.minX
        XCTAssertEqual(side, last.maxY - first.minY, accuracy: 2, "the board is square", file: file, line: line)
        XCTAssertLessThanOrEqual(side, 828, file: file, line: line)
        XCTAssertGreaterThanOrEqual(first.minX, window.minX, file: file, line: line)
    }

    /// Screenshots for review in Light, Dark and Night, kept in the result bundle. Off in normal runs:
    /// set `TEST_RUNNER_PS_TOUR=1` to run it.
    func testLayoutTour() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PS_TOUR"] != nil, "screenshot tour only")
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        for look in ["light", "dark", "night"] {
            let app = launchApp(["-uiTestAppearance", look])
            tourShot(app, "\(look)-home")
            startLevel("easy", in: app)
            XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
            firstEmptyCell(in: app).tap()
            app.buttons["number_1"].tap()
            tourShot(app, "\(look)-game")
            if isPad {
                XCUIDevice.shared.orientation = .landscapeLeft
                tourShot(app, "\(look)-game-landscape", settle: 2.5)
                XCUIDevice.shared.orientation = .portrait
                tourShot(app, "\(look)-game-back", settle: 2)
            }
            app.buttons["nightButton"].tap()
            XCTAssertTrue(element("nightSheet", in: app).waitForExistence(timeout: 3))
            tourShot(app, "\(look)-display")
            app.terminate()
            let second = launchApp(["-uiTestAppearance", look])
            second.buttons["tab_learn"].tap()
            tourShot(second, "\(look)-learn")
            second.buttons["learn_upNext"].tap()
            tourShot(second, "\(look)-lesson")
            second.terminate()
            let third = launchApp(["-uiTestAppearance", look])
            third.buttons["tab_journal"].tap()
            tourShot(third, "\(look)-journal")
            third.buttons["tab_play"].tap()
            third.buttons["importPuzzleButton"].firstMatch.tap()
            tourShot(third, "\(look)-import")
            if isPad {
                XCUIDevice.shared.orientation = .landscapeLeft
                tourShot(third, "\(look)-import-landscape", settle: 2.5)
                XCUIDevice.shared.orientation = .portrait
            }
            third.terminate()
        }
    }

    private func tourShot(_ app: XCUIApplication, _ name: String, settle: TimeInterval = 0.6) {
        Thread.sleep(forTimeInterval: settle)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "tour-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension PureSudokuUITests {
    /// Holds a landscape game on screen so `simctl io screenshot` can capture it (app screenshots of a
    /// rotated iPad come out misplaced). Off unless `TEST_RUNNER_PS_HOLD=<look>` is set.
    func testHoldLandscapeGame() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["PS_HOLD"] != nil, "screenshot hold only")
        let look = ProcessInfo.processInfo.environment["PS_HOLD"] ?? "light"
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launchApp(["-uiTestAppearance", look])
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        firstEmptyCell(in: app).tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 45)
    }
}
