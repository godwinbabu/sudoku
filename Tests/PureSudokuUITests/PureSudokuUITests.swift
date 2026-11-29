import XCTest

@MainActor
final class PureSudokuUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Launches past the first-night flow, which would otherwise cover the app whenever the
    /// simulator clock is after dark (CODESPEC 11.3).
    func launchApp(_ arguments: [String] = [], skipFirstNight: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = (skipFirstNight ? ["-uiTestSkipFirstNight"] : []) + arguments
        app.launch()
        return app
    }

    /// Finds a screen or overlay by identifier regardless of its element type.
    func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    /// Returns a stable query for the first empty cell (puzzles are random).
    func firstEmptyCell(in app: XCUIApplication) -> XCUIElement {
        let empty = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cell_' AND label ENDSWITH ' empty'")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 2))
        return app.buttons[empty.identifier]
    }

    /// Waits for `cell`'s label to end with `suffix`. Actions like Reset update the grid asynchronously.
    private func waitForLabel(of cell: XCUIElement, endingWith suffix: String, in app: XCUIApplication) -> Bool {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label ENDSWITH %@", cell.identifier, suffix))
            .firstMatch.waitForExistence(timeout: 2)
    }

    func testLaunchShowsDifficultyButtons() {
        let app = launchApp()
        XCTAssertTrue(app.buttons["difficulty_easy"].waitForExistence(timeout: 2))
        for level in ["medium", "hard", "expert", "master"] {
            XCTAssertTrue(app.buttons["difficulty_\(level)"].exists, level)
        }
        // Each level names the hardest technique it needs (CODESPEC 1, 2.2).
        let expert = app.buttons["difficulty_expert"].label
        XCTAssertTrue(expert.contains("Skyscraper, XY-Wing, X-Wing"), expert)
        XCTAssertTrue(app.buttons["difficulty_master"].label.contains("XY-Chain and beyond"), app.buttons["difficulty_master"].label)
        XCTAssertFalse(app.buttons["bedtimeToggle"].exists, "the Night bar is gone; the moon replaces it")
    }

    /// Play, Learn and Journal each show their screen and the moon (CODESPEC 3.1).
    func testTabsSwitch() {
        let app = launchApp()
        XCTAssertTrue(element("homeView", in: app).waitForExistence(timeout: 2))
        app.buttons["tab_learn"].tap()
        XCTAssertTrue(element("learnView", in: app).waitForExistence(timeout: 2))
        XCTAssertFalse(element("homeView", in: app).exists)
        XCTAssertTrue(app.buttons["nightButton"].exists, "Learn has the moon")
        app.buttons["tab_journal"].tap()
        XCTAssertTrue(element("journalView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(element("journal_row_master", in: app).exists, "the solved table has all five levels")
        XCTAssertTrue(app.buttons["nightButton"].exists, "Journal has the moon")
        XCTAssertTrue(app.buttons["tab_journal"].isSelected)
        app.buttons["tab_play"].tap()
        XCTAssertTrue(element("homeView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["tab_play"].isSelected)
    }

    /// Home starts an Expert game; back on Home, the Continue card resumes it.
    func testHomeStartsAnExpertGameAndContinues() {
        let app = launchApp()
        let expert = app.buttons["difficulty_expert"]
        XCTAssertTrue(expert.waitForExistence(timeout: 2))
        startLevel("expert", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Expert"].exists, "the header names the level")
        XCTAssertFalse(app.buttons["tab_play"].exists, "the game covers the tab bar")
        let cell = firstEmptyCell(in: app)
        let id = cell.identifier
        cell.tap()
        app.buttons["number_1"].tap()
        app.buttons["backButton"].tap()
        let card = element("continueCard", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 2))
        XCTAssertTrue(card.label.contains("Expert"), card.label)
        card.tap()
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons[id].label.hasSuffix("value 1"), "the same game, with its entry")
    }

    func testStartingGameShowsGridAndAllowsEntry() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let cell = firstEmptyCell(in: app)
        cell.tap()
        app.buttons["number_1"].tap()
        XCTAssertTrue(cell.label.hasSuffix("value 1"), cell.label)
    }

    func testCandidateModeAndReset() {
        let app = launchApp()
        startLevel("easy", in: app)
        let cell = firstEmptyCell(in: app)
        cell.tap()
        app.buttons["tool_notes"].tap()
        app.buttons["number_2"].tap()
        XCTAssertTrue(waitForLabel(of: cell, endingWith: "candidates 2", in: app), cell.label)
        app.buttons["moreButton"].tap()
        app.buttons["menu_restart"].tap()
        let confirm = app.buttons["confirm_action"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2), "the confirmation fades in after the menu closes")
        confirm.tap()
        XCTAssertTrue(waitForLabel(of: cell, endingWith: " empty", in: app), cell.label)
    }

    func testPauseAndResumeShowsOverlay() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        app.buttons["timerToggle"].tap()
        XCTAssertTrue(element("pauseOverlay", in: app).waitForExistence(timeout: 2))
        app.buttons["Resume"].tap()
        XCTAssertFalse(element("pauseOverlay", in: app).exists)
        app.buttons["timerToggle"].tap()
        XCTAssertTrue(element("pauseOverlay", in: app).waitForExistence(timeout: 2))
    }

    /// A two-finger tap anywhere in a game hushes the screen; a tap brings it back (CODESPEC 11.7).
    /// Over the Night sheet it does nothing.
    func testTwoFingerTapShowsHush() {
        let app = launchApp()
        startLevel("easy", in: app)
        let game = element("gameView", in: app)
        XCTAssertTrue(game.waitForExistence(timeout: 2))
        game.twoFingerTap()
        let hush = element("hushView", in: app)
        XCTAssertTrue(hush.waitForExistence(timeout: 2))
        hush.tap()
        XCTAssertTrue(app.buttons["tool_notes"].waitForExistence(timeout: 2))
        XCTAssertFalse(hush.exists)
        app.buttons["nightButton"].tap()
        let sheet = element("nightSheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        // On the sheet's title: the app, window and sheet container have no gesture point on iPhone Duo.
        sheet.staticTexts.firstMatch.twoFingerTap()
        XCTAssertFalse(hush.waitForExistence(timeout: 2), "no Hush over the Night sheet")
    }

    /// In Night, the first tap after waking from Hush reaches the control under it (issue #67).
    func testFirstTapAfterHushInNightWorks() {
        let app = launchApp(["-uiTestSlowHushFade"]) // a 3 s fade, so Back lands while it runs
        startLevel("easy", in: app)
        let game = element("gameView", in: app)
        XCTAssertTrue(game.waitForExistence(timeout: 2))
        app.buttons["nightButton"].tap()
        let sheet = element("nightSheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        app.buttons["night_appearance_night"].tap()
        app.buttons["night_close"].tap()
        XCTAssertTrue(waitForAbsence(sheet, timeout: 6))
        let back = app.buttons["backButton"]
        let backPoint = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: back.frame.midX, dy: back.frame.midY))
        let hush = element("hushView", in: app)
        // Waking right over Back must not also press it.
        game.twoFingerTap()
        XCTAssertTrue(hush.waitForExistence(timeout: 2))
        backPoint.tap()
        XCTAssertTrue(waitForAbsence(hush, timeout: 5))
        XCTAssertFalse(element("homeView", in: app).exists, "the wake tap does not press Back")
        game.twoFingerTap()
        XCTAssertTrue(hush.waitForExistence(timeout: 2))
        Thread.sleep(forTimeInterval: 4) // past the 3.5 s text fade, as in the report
        let start = Date() // before the wake tap, so any idle wait inside either tap counts
        hush.tap()
        back.tap()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5, "wake and Back both done while the 3 s fade still ran")
        XCTAssertTrue(element("homeView", in: app).waitForExistence(timeout: 2), "the first tap on Back works")
    }

    /// A cell with notes has one label, read once, not once per note slot (issue #58).
    func testNotesCellLabelIsReadOnce() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let cell = firstEmptyCell(in: app)
        cell.tap()
        app.buttons["tool_notes"].tap()
        app.buttons["number_2"].tap()
        let parts = cell.identifier.split(separator: "_").compactMap { Int($0) }
        let expected = "Row \(parts[0] + 1) column \(parts[1] + 1) candidates 2"
        let labelled = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label ENDSWITH 'candidates 2'", cell.identifier))
        XCTAssertTrue(labelled.firstMatch.waitForExistence(timeout: 2))
        XCTAssertEqual(cell.label, expected)
    }

    func testNotesBadgeToggles() {
        let app = launchApp()
        startLevel("easy", in: app)
        let notes = app.buttons["tool_notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 2))
        XCTAssertEqual(notes.value as? String, "Off")
        XCTAssertEqual(notes.label, "Notes", "the ON/OFF badge is not read twice")
        notes.tap()
        XCTAssertEqual(notes.value as? String, "On")
        XCTAssertTrue(app.staticTexts["Notes on — digits go in as pencil marks"].exists)
        notes.tap()
        XCTAssertEqual(notes.value as? String, "Off")
    }

    /// More → Reveal cell fills the selected empty cell; Clear generated notes shows only after Fill all notes.
    func testMoreMenuRevealsACellAndClearsGeneratedNotes() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        let empty = firstEmptyCell(in: app)
        let id = empty.identifier
        empty.tap()
        app.buttons["moreButton"].tap()
        XCTAssertFalse(app.buttons["menu_clearGeneratedNotes"].exists, "nothing generated yet")
        app.buttons["menu_revealCell"].tap()
        XCTAssertTrue(app.buttons[id].label.contains(" value "), app.buttons[id].label)
        app.buttons["moreButton"].tap()
        app.buttons["menu_fillNotes"].tap()
        app.buttons["moreButton"].tap()
        XCTAssertTrue(waitUntilHittable(app.buttons["menu_clearGeneratedNotes"]))
        app.buttons["menu_clearGeneratedNotes"].tap()
        let noted = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cell_' AND label CONTAINS ' candidates '"))
        XCTAssertEqual(noted.count, 0, "every note was generated, so none are left")
    }

    /// Hint card end to end: where to look → technique → why → Place · assisted → Undo (CODESPEC 6.3.1).
    /// The tools and keypad stay in place while the card is open.
    func testHintLadderAppliesAndUndoes() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let filled = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cell_' AND label CONTAINS ' value '"))
        let filledBefore = filled.count
        let keyFrame = app.buttons["number_1"].frame

        app.buttons["tool_hint"].tap()
        XCTAssertTrue(element("hintPanel", in: app).waitForExistence(timeout: 2))
        XCTAssertEqual(app.buttons["number_1"].frame, keyFrame, "the keypad does not move")
        XCTAssertTrue(app.buttons["tool_hint"].label.contains("Next step"), app.buttons["tool_hint"].label)
        let stepLabel = element("hintStep", in: app)
        let labels = ["Step 1 of 3", "Step 2 of 3", "Step 3 of 3"]
        for (index, label) in labels.enumerated() {
            XCTAssertTrue(stepLabel.label.hasPrefix(label), stepLabel.label)
            // v3: steps 1 and 2 have one Next button; Lesson joins the action at step 3 (CODESPEC 3.2).
            XCTAssertEqual(app.buttons["hint_lesson"].exists, index == 2, "Lesson at step 3 only")
            if index < 2 {
                XCTAssertFalse(app.buttons["hint_apply"].exists)
                app.buttons["hint_next"].tap()
            }
        }
        XCTAssertFalse(app.buttons["hint_next"].exists, "three steps only")
        let apply = app.buttons["hint_apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 2))
        XCTAssertTrue(apply.label.hasSuffix("· assisted"), apply.label)
        XCTAssertEqual(filled.count, filledBefore, "nothing changes before Place")
        apply.tap()

        XCTAssertFalse(element("hintPanel", in: app).exists)
        XCTAssertGreaterThan(filled.count, filledBefore, "Place put in the hinted digit")
        app.buttons["tool_undo"].tap()
        XCTAssertEqual(filled.count, filledBefore, "one Undo reverts the hint")
    }

    /// The coach from a hint: All patterns → page → Show me → Place · assisted → Undo (CODESPEC 6.3.3).
    func testCoachWalksPatternsAndApplies() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let filled = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cell_' AND label CONTAINS ' value '"))
        let filledBefore = filled.count
        let keyFrame = app.buttons["number_1"].frame

        app.buttons["tool_hint"].tap()
        app.buttons["hint_coach"].tap()
        XCTAssertTrue(element("coachPanel", in: app).waitForExistence(timeout: 2))
        XCTAssertFalse(element("hintPanel", in: app).exists)
        XCTAssertEqual(app.buttons["number_1"].frame, keyFrame, "the keypad does not move")
        let position = element("coachPosition", in: app)
        XCTAssertTrue(position.label.hasPrefix("Pattern 1 of"), position.label)
        if app.buttons["coach_forward"].isEnabled {
            app.buttons["coach_forward"].tap()
            XCTAssertTrue(position.label.hasPrefix("Pattern 2 of"), position.label)
            app.buttons["coach_back"].tap()
        }
        app.buttons["coach_definition"].tap()
        XCTAssertTrue(app.buttons["coach_lesson"].exists, "the definition offers the lesson")
        XCTAssertEqual(filled.count, filledBefore, "browsing changes nothing")

        app.buttons["coach_reveal"].tap()
        let apply = app.buttons["coach_apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 2))
        XCTAssertTrue(apply.label.hasSuffix("· assisted"), apply.label)
        apply.tap()
        XCTAssertFalse(element("coachPanel", in: app).exists)
        XCTAssertGreaterThan(filled.count, filledBefore, "the simplest pattern on an Easy board places a digit")
        app.buttons["tool_undo"].tap()
        XCTAssertEqual(filled.count, filledBefore)
    }

    /// A digit that repeats in the row is always wrong; the hint must point at it first and clear it.
    func testMistakeHintClearsTheWrongDigit() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let cell = firstEmptyCell(in: app)
        let parts = cell.identifier.split(separator: "_")
        // A digit already in the cell's row, or its column if the row is empty (puzzles are random).
        let peers = (0..<9).map { "cell_\(parts[1])_\($0)" } + (0..<9).map { "cell_\($0)_\(parts[2])" }
        let peerValue = peers.lazy.compactMap { id -> String? in
            let label = app.buttons[id].label
            guard let range = label.range(of: " value ") else { return nil }
            return String(label[range.upperBound...])
        }.first
        guard let digit = peerValue else { return XCTFail("row and column have no filled cell") }
        cell.tap()
        app.buttons["number_\(digit)"].tap()
        XCTAssertTrue(waitForLabel(of: cell, endingWith: "value \(digit)", in: app))

        app.buttons["tool_hint"].tap()
        XCTAssertTrue(app.buttons["hint_next"].waitForExistence(timeout: 2))
        app.buttons["hint_next"].tap()
        XCTAssertTrue(element("hintStep", in: app).label.hasSuffix("Mistake"), element("hintStep", in: app).label)
        app.buttons["hint_next"].tap()
        let clear = app.buttons["hint_apply"]
        XCTAssertTrue(clear.waitForExistence(timeout: 2))
        XCTAssertEqual(clear.label, "Clear it")
        clear.tap()
        XCTAssertFalse(element("hintPanel", in: app).exists)
        XCTAssertTrue(waitForLabel(of: cell, endingWith: " empty", in: app), cell.label)
    }

    /// Taps a level on Home. A game left unfinished by an earlier test asks first; take New.
    func startLevel(_ level: String, in app: XCUIApplication) {
        app.buttons["difficulty_\(level)"].tap()
        let replace = app.buttons["confirm_action"]
        if replace.waitForExistence(timeout: 1), element("confirmDialog", in: app).exists { replace.tap() }
    }

    /// Sets Journal → Show timer and returns to Home (from a game, it goes back first); returns
    /// whether it was on before.
    private func setShowTimer(_ on: Bool, in app: XCUIApplication) -> Bool {
        if !app.buttons["tab_journal"].exists { app.buttons["backButton"].tap() }
        app.buttons["tab_journal"].tap()
        let toggle = element("journal_showTimer", in: app) // a switch on iOS 17+, a button on 16
        XCTAssertTrue(toggle.waitForExistence(timeout: 2))
        for _ in 0..<4 where !toggle.isHittable { app.swipeUp() }
        let wasOn = toggle.value as? String == "On"
        if wasOn != on { toggle.tap() }
        XCTAssertEqual(toggle.value as? String, on ? "On" : "Off")
        app.buttons["tab_play"].tap()
        return wasOn
    }

    /// Every cell's label, in reading order.
    private func boardLabels(in app: XCUIApplication) -> [String] {
        (0..<9).flatMap { row in (0..<9).map { app.buttons["cell_\(row)_\($0)"].label } }
    }

    /// Journal → Licences, then Night from the moon and a game in Night (CODESPEC 3.3, 11).
    func testJournalLicencesAndANightGame() {
        let app = launchApp()
        app.buttons["tab_journal"].tap()
        let licences = element("journal_licences", in: app)
        XCTAssertTrue(licences.waitForExistence(timeout: 2))
        scrollClearOfTabBar(licences, in: app, swipes: 12)
        licences.tap()
        XCTAssertTrue(element("licencesView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'SIL OPEN FONT LICENSE'")).firstMatch.exists,
                      "the OFL text ships with the app")
        XCTAssertFalse(app.buttons["tab_play"].exists, "Licences covers the tab bar")
        app.buttons["licences_back"].tap()
        XCTAssertTrue(waitUntilHittable(app.buttons["tab_play"]))
        app.buttons["tab_play"].tap()

        let original = setAppearance("night", in: app)
        XCTAssertTrue(waitUntilHittable(app.buttons["difficulty_easy"]))
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        snapshot(app, "night-game")
        app.buttons["backButton"].tap()
        restoreAppearance(original, in: app) // leave the app as found
    }

    /// Opens an Easy game from Home, checks for the timer, and goes back.
    private func gameShowsTimer(in app: XCUIApplication) -> Bool {
        app.buttons["tab_play"].tap()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        let shows = element("timerLabel", in: app).waitForExistence(timeout: 1)
        app.buttons["backButton"].tap()
        return shows
    }

    /// What `setAppearance` found, so a test can put it back.
    private struct AppearanceState {
        let appearance: String
        let nightAfterDark: Bool
    }

    /// Picks Light, Dark or Night in the Display sheet and sets Night after dark (off by default, so the
    /// clock can't change the look); returns what was set before.
    @discardableResult
    private func setAppearance(_ appearance: String, nightAfterDark: Bool = false, in app: XCUIApplication) -> AppearanceState? {
        app.buttons["nightButton"].tap()
        let sheet = element("nightSheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        let original = ["light", "dark", "night"].first { app.buttons["night_appearance_\($0)"].isSelected }
        let afterDark = element("night_afterDark", in: app) // a switch on iOS 17+, a button on 16
        let wasOn = afterDark.waitForExistence(timeout: 1) && afterDark.value as? String == "On"
        app.buttons["night_appearance_\(appearance)"].tap()
        if wasOn != nightAfterDark { afterDark.tap() }
        app.buttons["night_close"].tap()
        XCTAssertTrue(waitForAbsence(sheet))
        return original.map { AppearanceState(appearance: $0, nightAfterDark: wasOn) }
    }

    private func restoreAppearance(_ state: AppearanceState?, in app: XCUIApplication) {
        guard let state else { return }
        setAppearance(state.appearance, nightAfterDark: state.nightAfterDark, in: app)
    }

    /// The moon opens the Night sheet on the main menu and in a game; the backdrop and × close it (CODESPEC 11.7).
    func testMoonOpensTheNightSheet() {
        let app = launchApp()
        let moon = app.buttons["nightButton"]
        XCTAssertTrue(moon.waitForExistence(timeout: 2))
        moon.tap()
        let sheet = element("nightSheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        XCTAssertTrue(element("night_afterDark", in: app).exists)
        XCTAssertTrue(app.buttons["night_clarity_bold"].exists)
        app.buttons["night_close"].tap()
        XCTAssertTrue(waitForAbsence(sheet), "× closes the sheet")

        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 2))
        let gameMoon = app.buttons["nightButton"]
        XCTAssertTrue(waitUntilHittable(gameMoon))
        gameMoon.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        // Tap the backdrop halfway between the top of the screen and the panel.
        let panelTop = sheet.frame.minY
        XCTAssertGreaterThanOrEqual(panelTop, 56, "some backdrop always shows")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: panelTop / 2)).tap()
        XCTAssertTrue(waitForAbsence(sheet), "the backdrop closes the sheet")
        XCTAssertTrue(element("gameView", in: app).exists, "still in the game")
    }

    /// Every Night sheet control can be reached, scrolling if the screen is small (iPhone SE).
    func testNightSheetControlsAreReachable() {
        let app = launchApp()
        let moon = app.buttons["nightButton"]
        XCTAssertTrue(moon.waitForExistence(timeout: 2))
        moon.tap()
        let sheet = element("nightSheet", in: app)
        XCTAssertTrue(sheet.waitForExistence(timeout: 2))
        let ids = ["light", "dark", "night"].map { "night_appearance_\($0)" }
        let original = ids.first { app.buttons[$0].isSelected }
        app.buttons["night_appearance_night"].tap()
        let controls = ids + ["night_afterDark"] + ["readingLamp", "lightsOut", "redLight"].map { "night_preset_\($0)" }
            + ["night_glow", "night_warmth"] + ["standard", "large", "bold"].map { "night_clarity_\($0)" }
            + ["night_drift", "night_calibrate"]
        for id in controls {
            let control = element(id, in: app)
            XCTAssertTrue(control.waitForExistence(timeout: 2), id)
            for _ in 0..<4 where !control.isHittable { sheet.swipeUp() }
            XCTAssertTrue(control.isHittable, "\(id) can be reached")
        }
        let close = app.buttons["night_close"]
        for _ in 0..<4 where !close.isHittable { sheet.swipeDown() }
        if let original { app.buttons[original].tap() } // leave the app as found
        close.tap()
        XCTAssertTrue(waitForAbsence(sheet))
    }

    /// First night, without the skip argument: picking Night in the Display sheet shows the flow on
    /// top; it runs to the end and returns to the sheet (CODESPEC 11.3).
    func testFirstNightShowsAboveSettingsAndCompletes() {
        let app = launchApp(["-uiTestFirstNight"], skipFirstNight: false)
        XCTAssertFalse(element("firstNight", in: app).exists, "Day: no first night yet")
        app.buttons["nightButton"].tap()
        XCTAssertTrue(app.buttons["night_appearance_night"].waitForExistence(timeout: 2))
        app.buttons["night_appearance_night"].tap()

        XCTAssertTrue(element("firstNight", in: app).waitForExistence(timeout: 3))
        let calibrate = app.buttons["firstNight_calibrate"]
        XCTAssertTrue(waitUntilHittable(calibrate), "the flow is on top")
        calibrate.tap()
        let tile = app.buttons["calibrate_14"]
        XCTAssertTrue(tile.waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["calibrate_cancel"].exists, "first run has no Cancel")
        tile.tap()
        app.buttons["calibrate_use"].tap()
        XCTAssertTrue(app.staticTexts["Glow set to 55%."].waitForExistence(timeout: 2))
        app.buttons["firstNight_start"].tap()
        XCTAssertTrue(waitForAbsence(element("firstNight", in: app)))
        // The flow closes the Display sheet first (CODESPEC 7.1); reopen it to leave the app in Light.
        XCTAssertTrue(waitUntilHittable(app.buttons["nightButton"]))
        app.buttons["nightButton"].tap()
        let light = app.buttons["night_appearance_light"]
        XCTAssertTrue(waitUntilHittable(light))
        light.tap() // leave the app in Light
        app.buttons["night_close"].tap()
    }

    /// Learn: Up next, then five tiers of techniques (CODESPEC 12.5).
    func testLearnShowsTheTiers() {
        let app = launchApp()
        app.buttons["tab_learn"].tap()
        XCTAssertTrue(element("learnView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["learn_fullHouse"].exists)
        for tier in ["beginner", "intermediate", "advanced", "expert", "esoteric"] {
            let label = element("learn_tier_\(tier)", in: app)
            for _ in 0..<6 where !label.exists || !label.isHittable { app.swipeUp() }
            XCTAssertTrue(label.exists, tier)
        }
        XCTAssertTrue(app.buttons["learn_bugPlusOne"].exists, "the last tier has its techniques")
    }

    /// Learn → a scripted lesson → step through it → Practise (CODESPEC 12.5).
    func testLearnShowsALessonWithPractice() {
        let app = launchApp()
        openPointingLesson(in: app)
        XCTAssertTrue(element("lessonBoard", in: app).waitForExistence(timeout: 5))
        let progress = element("lesson_progress", in: app)
        XCTAssertEqual(progress.label, "Step 1 of 4")
        XCTAssertFalse(app.buttons["lesson_previous"].isEnabled, "no step before the first")
        let first = element("lesson_stepText", in: app).label
        app.buttons["lesson_next"].tap()
        XCTAssertEqual(progress.label, "Step 2 of 4")
        XCTAssertNotEqual(element("lesson_stepText", in: app).label, first)
        app.buttons["lesson_previous"].tap()
        XCTAssertEqual(element("lesson_stepText", in: app).label, first, "back one step")
        snapshot(app, "lesson")
        stepToPractise(in: app)
        XCTAssertEqual(progress.label, "Step 4 of 4")
        XCTAssertFalse(app.buttons["lesson_next"].exists, "Next becomes Practise")
        app.buttons["lesson_practise"].tap()
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5), "Practise opens a puzzle")
    }

    /// Taps Next until the lesson's last step shows Practise.
    func stepToPractise(in app: XCUIApplication) {
        let next = app.buttons["lesson_next"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        for _ in 0..<8 where next.exists { next.tap() }
        XCTAssertTrue(app.buttons["lesson_practise"].waitForExistence(timeout: 2))
    }

    /// Goodnight after a practice solve goes back to the main menu, not the lesson (CODESPEC 3.2).
    func testGoodnightFromPracticeReturnsToMenu() {
        let app = launchApp(["-uiTestNearlySolved"])
        openPointingLesson(in: app)
        stepToPractise(in: app)
        app.buttons["lesson_practise"].tap()
        firstEmptyCell(in: app).tap()
        // One cell is left, so only its digit's key is still enabled.
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'number_' AND isEnabled == true")).firstMatch.tap()
        XCTAssertTrue(app.buttons["solved_goodnight"].waitForExistence(timeout: 3))
        app.buttons["solved_goodnight"].tap()
        let goodnight = element("goodnightView", in: app)
        XCTAssertTrue(goodnight.waitForExistence(timeout: 2))
        goodnight.tap()
        XCTAssertTrue(app.buttons["difficulty_easy"].waitForExistence(timeout: 3), "back on Home")
        XCTAssertFalse(element("lessonView", in: app).exists, "not the lesson")
    }

    /// Learn tab → the Pointing lesson.
    func openPointingLesson(in app: XCUIApplication) {
        app.buttons["tab_learn"].tap()
        XCTAssertTrue(element("learnView", in: app).waitForExistence(timeout: 2))
        let lesson = app.buttons["learn_pointing"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 2))
        for _ in 0..<4 where !lesson.isHittable { app.swipeUp() }
        lesson.tap()
    }

    /// Swipes up until `element` sits fully above the app's tab bar (or the window's bottom).
    /// isHittable stays true while a row is half under the tab bar, and a tap there hits the tab (#79).
    func scrollClearOfTabBar(_ element: XCUIElement, in app: XCUIApplication, swipes: Int = 8) {
        let tab = app.buttons["tab_play"]
        let bottom = tab.exists ? tab.frame.minY : app.windows.firstMatch.frame.maxY
        let top: CGFloat = 60 // below the status bar
        for _ in 0..<swipes {
            guard element.exists else { app.swipeUp(); continue }
            let frame = element.frame
            if frame.maxY <= bottom && frame.minY >= top { return }
            // Drag just far enough, without a fling: a swipe can carry a tall row past the top.
            let distance = frame.maxY > bottom ? min(frame.maxY - bottom + 16, 300) : max(frame.minY - top - 16, -300)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)))
        }
    }

    func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let gone = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: element)], timeout: timeout) == .completed
    }

    func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "hint-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

// Phase 5 flows: replace, lesson round trip, Journal timer.
extension PureSudokuUITests {
    /// A level with an unfinished game asks before replacing it: Continue resumes it, New starts over.
    func testLevelAsksBeforeReplacingAnUnfinishedGame() {
        let app = launchApp()
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        let cell = firstEmptyCell(in: app)
        let id = cell.identifier
        cell.tap()
        app.buttons["number_1"].tap()
        let board = boardLabels(in: app)
        app.buttons["backButton"].tap()

        app.buttons["difficulty_easy"].tap()
        let dialog = element("confirmDialog", in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 2), "asks first")
        XCTAssertTrue(app.staticTexts["Replace your unfinished Easy game?"].exists)
        app.buttons["confirm_continue"].tap()
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[id].label.hasSuffix("value 1"), "Continue resumes the same game")
        app.buttons["backButton"].tap()

        app.buttons["difficulty_easy"].tap()
        XCTAssertTrue(dialog.waitForExistence(timeout: 2))
        app.buttons["confirm_action"].tap()
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        XCTAssertNotEqual(boardLabels(in: app), board, "New starts a different puzzle")
        app.buttons["backButton"].tap()

        app.buttons["difficulty_easy"].tap() // nothing entered yet: no question
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(dialog.exists)
    }

    /// Hint → Lesson → that technique's lesson; Back returns to the same game, and its timer runs again.
    func testHintLessonReturnsToTheSameGame() throws {
        let app = launchApp()
        let timerWasOn = setShowTimer(true, in: app) // an earlier test may have left it off
        addTeardownBlock { _ = self.setShowTimer(timerWasOn, in: app) } // runs even if the test fails
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        let board = boardLabels(in: app) // no entry: a wrong one would make the hint a mistake card
        app.buttons["tool_hint"].tap()
        XCTAssertTrue(app.buttons["hint_next"].waitForExistence(timeout: 2))
        app.buttons["hint_next"].tap()
        app.buttons["hint_next"].tap()
        let lesson = app.buttons["hint_lesson"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 2))
        // "Step 3 of 3: Hidden Single" names the technique.
        let technique = try XCTUnwrap(element("hintStep", in: app).label.components(separatedBy: ": ").last)
        lesson.tap()
        XCTAssertTrue(element("lessonBoard", in: app).waitForExistence(timeout: 5), "the lesson is pushed")
        XCTAssertEqual(element("lesson_title", in: app).label, technique, "the hint's technique")
        app.buttons["lesson_back"].tap()
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 3))
        app.buttons["hint_close"].tap()
        XCTAssertEqual(boardLabels(in: app), board, "the same game")
        let timer = element("timerLabel", in: app)
        XCTAssertTrue(timer.waitForExistence(timeout: 2))
        let before = timer.label
        let ticked = NSPredicate(format: "label != %@", before)
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: ticked, object: timer)], timeout: 4), .completed,
                       "the timer runs again")
    }

    /// Journal shows the version line; Show build number pins it on every screen (CODESPEC 3.3).
    func testShowBuildNumberPinsTheVersionLine() {
        let app = launchApp()
        app.buttons["tab_journal"].tap()
        let toggle = element("journal_showBuildNumber", in: app) // a switch on iOS 17+, a button on 16
        XCTAssertTrue(toggle.waitForExistence(timeout: 2))
        // Hittable is not enough: a row behind the tab bar still reports hittable.
        for _ in 0..<8 where !toggle.isHittable || toggle.frame.maxY > app.buttons["tab_play"].frame.minY { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["journal_version"].label.hasPrefix("Version "))
        // Off by default (a unit test checks that); a failed earlier run may have left it on.
        if toggle.value as? String == "On" { toggle.tap() }
        let label = element("buildLabel", in: app)
        XCTAssertFalse(label.exists, "off: no pinned label")
        toggle.tap()
        addTeardownBlock { // leave the app as found
            app.buttons["tab_journal"].tap()
            for _ in 0..<8 where !toggle.isHittable || toggle.frame.maxY > app.buttons["tab_play"].frame.minY { app.swipeUp() }
            if toggle.value as? String == "On" { toggle.tap() }
        }
        XCTAssertTrue(label.waitForExistence(timeout: 2))
        XCTAssertEqual(label.label, app.staticTexts["journal_version"].label)
        app.buttons["tab_play"].tap()
        XCTAssertTrue(label.exists, "pinned on every screen")
        XCTAssertGreaterThanOrEqual(label.frame.minY, app.buttons["tab_play"].frame.maxY, "below the tab bar, not over it")
        startLevel("easy", in: app)
        XCTAssertTrue(app.buttons["number_9"].waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(label.frame.minY, app.buttons["number_9"].frame.maxY, "below the number pad, not over it")
        let padBottom = app.buttons["number_9"].frame.maxY
        app.buttons["moreButton"].tap()
        app.buttons["menu_hush"].tap()
        let hush = element("hushView", in: app)
        XCTAssertTrue(hush.waitForExistence(timeout: 2))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: label)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 2), .completed, "Hush stays pure black")
        hush.tap()
        XCTAssertTrue(label.waitForExistence(timeout: 2), "back after Hush")
        XCTAssertEqual(app.buttons["number_9"].frame.maxY, padBottom, "the game did not move")
        app.buttons["backButton"].tap()
        app.buttons["tab_journal"].tap()
        for _ in 0..<8 where !toggle.isHittable || toggle.frame.maxY > app.buttons["tab_play"].frame.minY { app.swipeUp() }
        toggle.tap()
        let off = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: label)
        XCTAssertEqual(XCTWaiter().wait(for: [off], timeout: 2), .completed, "off again: gone")
    }

    /// The Assists settings live in Journal; Show timer off hides the game timer (CODESPEC 3.3).
    func testJournalShowTimerHidesTheTimer() {
        let app = launchApp()
        app.buttons["tab_journal"].tap()
        let timer = element("journal_showTimer", in: app) // a switch on iOS 17+, a button on 16
        XCTAssertTrue(timer.waitForExistence(timeout: 2))
        for _ in 0..<4 where !timer.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["journal_mistakes_never"].exists)
        XCTAssertTrue(app.buttons["journal_notation_grid"].exists)
        let wasOn = setShowTimer(true, in: app)
        addTeardownBlock { _ = self.setShowTimer(wasOn, in: app) } // leave the app as found
        XCTAssertTrue(gameShowsTimer(in: app), "Show timer on: the game shows it")
        _ = setShowTimer(false, in: app) // checks the toggle reads "Off"
        XCTAssertFalse(gameShowsTimer(in: app), "Show timer off: no timer")
    }
}

/// Import (CODESPEC 3.4).
extension PureSudokuUITests {
    /// The round import button beside the tab bar (CODESPEC 3.1).
    private func tapImportButton(in app: XCUIApplication) {
        let button = app.buttons["importPuzzleButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 2))
        XCTAssertTrue(button.isHittable)
        button.tap()
    }

    /// The import button also shows on Journal and Learn; it opens Import on the Play tab (CODESPEC 3.1).
    func testImportFromAnotherTabOpensImportOnPlay() {
        let app = launchApp()
        app.buttons["tab_journal"].tap()
        tapImportButton(in: app)
        XCTAssertTrue(element("importSource", in: app).waitForExistence(timeout: 2))
        app.buttons["importDiscard"].tap()
        XCTAssertTrue(app.buttons["tab_play"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["tab_play"].isSelected, "back on Play")
    }

    func testImportButtonOpensImportScreen() {
        let app = launchApp()
        tapImportButton(in: app)
        XCTAssertTrue(element("importPuzzleView", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(element("importSource", in: app).exists, "import starts on Source")
        XCTAssertTrue(app.buttons["importChoosePhoto"].exists)
        XCTAssertTrue(app.buttons["importTypeItIn"].exists)
        XCTAssertTrue(app.buttons["importPaste"].exists)
    }

    /// Type it in → Check the grid: a repeated digit is named and blocks Start; clearing it lifts that.
    func testImportCheckTheGridFlagsAConflict() {
        let app = launchApp()
        tapImportButton(in: app)
        app.buttons["importTypeItIn"].tap()
        XCTAssertTrue(element("importReview", in: app).waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["CHECK THE GRID"].exists)
        let start = app.buttons["importStartPuzzle"]
        XCTAssertFalse(start.isEnabled, "an empty grid can't start")
        let first = app.buttons.matching(NSPredicate(format: "label == 'Row 4 column 1 empty'")).firstMatch
        let second = app.buttons.matching(NSPredicate(format: "label == 'Row 4 column 5 empty'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 2))
        first.tap()
        app.buttons["number_4"].tap()
        second.tap()
        app.buttons["number_4"].tap()
        let conflict = element("importConflictLegend", in: app)
        XCTAssertTrue(conflict.waitForExistence(timeout: 2))
        XCTAssertTrue(conflict.label.contains("Two 4s in"), conflict.label)
        XCTAssertFalse(start.isEnabled)
        app.buttons["importClearCell"].tap() // the second cell is still selected
        XCTAssertTrue(element("importStatus", in: app).waitForExistence(timeout: 2))
        XCTAssertFalse(conflict.exists)
        app.buttons["importStartOver"].tap()
        XCTAssertTrue(element("importSource", in: app).waitForExistence(timeout: 2), "Start over goes back to Source")
        app.buttons["importDiscard"].tap()
        XCTAssertTrue(element("homeView", in: app).waitForExistence(timeout: 2))
    }
}

// Night highlights (issue #93) and the Dark theme (issue #94).
extension PureSudokuUITests {
    /// In Night the board's highlights are visible: a selected given's row-mate (peer) and another copy of
    /// its digit (same) render brighter than a plain cell, and the selection brightest (issue #93).
    func testNightHighlightsRender() {
        let app = launchApp()
        let original = setAppearance("night", in: app)
        XCTAssertTrue(waitUntilHittable(app.buttons["difficulty_easy"]))
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))
        let brightness = highlightBrightness(in: app)
        XCTAssertEqual(brightness, brightness.sorted(), "plain < peer < same < selected: \(brightness)")
        XCTAssertEqual(Set(brightness).count, 4, "each highlight is visible: \(brightness)")
        app.buttons["backButton"].tap()
        restoreAppearance(original, in: app) // leave the app as found
    }

    /// Dark draws the Dark theme with the v3 focus tint; switching to Light from the game's moon
    /// repaints the board at once (CODESPEC 11.7).
    func testDarkShowsTheDarkTheme() {
        let app = launchApp()
        let original = setAppearance("dark", in: app)
        XCTAssertTrue(waitUntilHittable(app.buttons["difficulty_easy"]))
        startLevel("easy", in: app)
        XCTAssertTrue(element("gameView", in: app).waitForExistence(timeout: 5))

        let brightness = highlightBrightness(in: app)
        // Dark: the board is #151517 (sum 65), far from Light's ~765. The selection's row, column and box
        // carry the focus tint; the same digit elsewhere gets the `same` fill.
        let (plain, peer, same, selected) = (brightness[0], brightness[1], brightness[2], brightness[3])
        XCTAssertTrue((40...120).contains(plain), "Dark board: \(brightness)")
        XCTAssertGreaterThan(peer, plain + 5, "peers are tinted: \(brightness)")
        XCTAssertEqual(selected, peer, accuracy: 4, "the selected cell shares the tint; its ring marks it: \(brightness)")
        XCTAssertGreaterThan(same, plain + 5, "the same digit is filled: \(brightness)")

        setAppearance("light", in: app)
        let plainNow = highlightBrightness(in: app)[0]
        XCTAssertGreaterThan(plainNow, 600, "Light: \(plainNow)")
        app.buttons["backButton"].tap()
        restoreAppearance(original, in: app) // leave the app as found
    }

    /// Selects a given whose digit appears again out of its sight, and returns the rendered fill brightness of
    /// a plain cell, a peer, the other copy (same) and the selected cell, in that order.
    private func highlightBrightness(in app: XCUIApplication) -> [Int] {
        let labels = boardLabels(in: app)
        func digit(_ index: Int) -> String? { labels[index].components(separatedBy: " value ").dropFirst().first }
        func sees(_ a: Int, _ b: Int) -> Bool {
            a / 9 == b / 9 || a % 9 == b % 9 || (a / 27 == b / 27 && a % 9 / 3 == b % 9 / 3)
        }
        var pick: (selected: Int, same: Int)?
        for a in 0..<81 where pick == nil {
            guard let value = digit(a) else { continue }
            if let b = (0..<81).first(where: { $0 != a && digit($0) == value && !sees(a, $0) }) { pick = (a, b) }
        }
        guard let (selected, same) = pick else { XCTFail("no repeated digit on the board"); return [] }
        let value = digit(selected)
        let peer = (0..<81).first { $0 != selected && sees(selected, $0) && digit($0) != value }!
        let plain = (0..<81).first { !sees(selected, $0) && digit($0) != value }!
        func cell(_ index: Int) -> XCUIElement { app.buttons["cell_\(index / 9)_\(index % 9)"] }
        cell(selected).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5)) // the highlight animates in
        let shot = XCUIScreen.main.screenshot().image
        return [plain, peer, same, selected].map { fillBrightness(of: cell($0).frame, in: shot) }
    }

    private func fillBrightness(of frame: CGRect, in image: UIImage) -> Int {
        // The top edge's middle: outside the 3 pt inset rings, and clear of the board's rounded corners.
        let point = CGPoint(x: (frame.midX * image.scale).rounded(.down), y: ((frame.minY + 2.5) * image.scale).rounded(.down))
        guard let pixel = image.cgImage?.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))) else { return -1 }
        var rgba = [UInt8](repeating: 0, count: 4)
        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drawn ? Int(rgba[0]) + Int(rgba[1]) + Int(rgba[2]) : -1
    }
}

/// Clock text moves on while its screen stays open: `-uiTestClock` starts the screen clock just before
/// a boundary, then the test waits for the text to change without leaving the screen.
extension PureSudokuUITests {
    private func waitForLabel(_ element: XCUIElement, _ predicate: String, _ value: String, timeout: TimeInterval) -> Bool {
        let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label \(predicate) %@", value), object: element)
        return XCTWaiter().wait(for: [change], timeout: timeout) == .completed
    }

    /// Home's date line moves on at midnight (CODESPEC 3.1).
    func testHomeDateLineMovesOnAtMidnight() {
        let app = launchApp(["-uiTestClock", "2026-11-30T23:59:30"])
        let line = app.staticTexts["screenHead_line"]
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        let before = line.label
        XCTAssertTrue(waitForLabel(line, "!=", before, timeout: 50), "the date moved on while Home stayed open")
    }

    /// The Solved greeting follows the clock past noon while the panel stays open (CODESPEC 3.2).
    func testSolvedGreetingMovesOnAtNoon() {
        let app = launchApp(["-uiTestNearlySolved", "-uiTestClock", "2026-11-30T11:58:30"])
        openPointingLesson(in: app)
        stepToPractise(in: app)
        app.buttons["lesson_practise"].tap()
        firstEmptyCell(in: app).tap()
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'number_' AND isEnabled == true")).firstMatch.tap()
        let greeting = app.staticTexts["solved_greeting"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 3))
        XCTAssertEqual(greeting.label, "Good morning", "solved before noon")
        XCTAssertTrue(waitForLabel(greeting, "==", "Good afternoon", timeout: 100), "the greeting moved on at noon")
    }

    /// The first-night greeting follows the clock past noon while the flow stays open (CODESPEC 11.3).
    func testFirstNightGreetingMovesOnAtNoon() {
        let app = launchApp(["-uiTestFirstNight", "-uiTestClock", "2026-11-30T11:59:00"], skipFirstNight: false)
        app.buttons["nightButton"].tap()
        XCTAssertTrue(app.buttons["night_appearance_night"].waitForExistence(timeout: 2))
        app.buttons["night_appearance_night"].tap()
        XCTAssertTrue(app.staticTexts["Good morning."].waitForExistence(timeout: 5), "shown before noon")
        XCTAssertTrue(app.staticTexts["Good afternoon."].waitForExistence(timeout: 80), "the greeting moved on at noon")
    }
}
