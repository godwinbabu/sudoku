import SwiftUI

/// The game screen (CODESPEC 3.2): header, board, hint slot, four tools and the 1×9 keypad.
struct GameView: View {
    @Environment(AppController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @Environment(\.popToRoot) private var popToRoot
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.psPalette) private var basePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var viewModel: GameViewModel
    @State private var showsMenu = false
    @State private var isHushed = false
    @State private var pausedForHush = false
    @State private var pausedForFirstNight = false
    @State private var isGoodnight = false
    @State private var lessonTechnique: Technique?
    @State private var techniques: [String] = []
    @State private var drift = DriftController()
    private let difficulty: Difficulty

    init(viewModel: GameViewModel, difficulty: Difficulty) {
        _viewModel = State(wrappedValue: viewModel)
        self.difficulty = difficulty
    }

    /// The screen's palette, with this session's Drift offset at night (CODESPEC 11.3).
    private var palette: PSPalette {
        guard drift.steps > 0 else { return basePalette }
        return DriftController.apply(steps: drift.steps, to: controller.settings).palette(isNight: true)
    }

    private var driftIsActive: Bool { basePalette.isNight && controller.settings.drift }

    private func updateDrift() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { drift.update(active: driftIsActive) }
        if controller.driftSteps != drift.steps { controller.driftSteps = drift.steps } // the backlight drifts too
    }

    /// The hint card's reserved slot: room for a three-line body and its 44 pt buttons (CODESPEC 3.2).
    static let hintSlotHeight: CGFloat = 170
    /// Navigation row, gaps, hint slot, the bars and the gap above them (everything but the board). Keep in
    /// step with the header (44), the tool bar (52, `bars`) and the keypad (64): the keypad leaves the screen
    /// on short phones if these grow without this.
    static let chromeHeight: CGFloat = 44 + 8 + 10 + hintSlotHeight + 8 + 52 + 8 + 64

    /// The board's side: screen width − 12, smaller only when the screen is too short for the board, the
    /// hint slot and the bars together (CODESPEC 3.2), so the keypad always stays on screen.
    static let minBoardSide: CGFloat = 120

    /// True when the window is too short for the board at its floor, so the top part scrolls.
    static func scrolls(height: CGFloat, barsBottom: CGFloat) -> Bool {
        forcesScroll || height - chromeHeight - barsBottom < minBoardSide
    }

    static func boardSide(width: CGFloat, height: CGFloat, barsBottom: CGFloat) -> CGFloat {
        max(minBoardSide, min(width - 12, height - chromeHeight - barsBottom))
    }

    var body: some View {
        let theme = palette
        let isDone = viewModel.state.isCompleted
        GeometryReader { geometry in
            // The bars sit 28 pt above the screen's bottom edge, inside the home-indicator area, but stay
            // above the pinned build number's strip when it shows.
            let barsBottom = controller.settings.showBuildNumber ? max(0, 28 - geometry.safeAreaInsets.bottom)
                : 28 - geometry.safeAreaInsets.bottom
            let side = Self.boardSide(width: geometry.size.width, height: geometry.size.height, barsBottom: barsBottom)
            // Too short for the 120 pt board floor: the header, board and hint scroll; the bars stay put.
            let scrolls = !isDone && Self.scrolls(height: geometry.size.height, barsBottom: barsBottom)
            VStack(spacing: 0) {
                // The header, board, tools and keypad must fit one screen (CODESPEC 9): the board,
                // tools and keys keep a fixed size and show the Large Content Viewer instead.
                if scrolls {
                    ScrollView {
                        VStack(spacing: 0) {
                            header(theme: theme)
                            boardArea(theme: theme, side: side).padding(.top, 8)
                            hintArea(theme: theme, isDone: isDone, grows: true)
                        }
                    }.scrollIndicators(.hidden)
                    bars(theme: theme)
                        .padding(.horizontal, 12)
                        .padding(.bottom, barsBottom)
                } else {
                    header(theme: theme)
                    boardArea(theme: theme, side: side)
                        .padding(.top, 8)
                    if isDone {
                        // Redrawn each minute, so the greeting follows the clock while the panel stays open.
                        TimelineView(.everyMinute) { context in
                            SolvedPanel(theme: theme, greeting: GameViewModel.greeting(at: context.date), summary: solvedSummary,
                                        note: solvedNote, techniques: techniques, bottomPadding: barsBottom + 6,
                                        onAnother: another, onGoodnight: { isGoodnight = true })
                        }
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .transition(.opacity)
                    } else {
                        hintArea(theme: theme, isDone: isDone)
                        Spacer(minLength: 8)
                        bars(theme: theme)
                            .padding(.horizontal, 12)
                            .padding(.bottom, barsBottom)
                    }
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.6), value: isDone)
            .frame(width: geometry.size.width)
        }
        .background(theme.bg.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { menu(theme: theme) }
        .overlay { confirmation(theme: theme) }
        .overlay {
            Group {
                if isHushed {
                    BlackoutView(theme: theme, text: "Tap anywhere to return", onTap: endHush)
                        .accessibilityIdentifier("hushView")
                } else if isGoodnight {
                    BlackoutView(theme: theme, text: "Sleep well.", serif: true) { popToRoot() }
                        .accessibilityIdentifier("goodnightView")
                }
            }
            // A blackout still fading out must not take the next tap (issue #67).
            .allowsHitTesting(isHushed || isGoodnight)
        }
        .background(TwoFingerTapCatcher(action: hush))
        .environment(\.psPalette, theme)
        // Drift is checked every 10 s; it only steps every 90 s. The loop ends with the screen.
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                updateDrift()
            }
        }
        .onChange(of: driftIsActive) { updateDrift() }
        .onChange(of: controller.showsFirstNight) { _, shows in firstNightChanged(shows) }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showsMenu)
        .animation(reduceMotion ? nil : .easeInOut(duration: Self.hushFade), value: isHushed)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isGoodnight)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(isHushed || isGoodnight || (theme.isNight && controller.settings.hideStatusBarInGames))
        .onChange(of: theme.isNight || isHushed || isGoodnight) { _, new in controller.hidesHomeIndicator = new }
        .onChange(of: isHushed || isGoodnight) { _, new in
            controller.showsBlackout = new
            controller.endBlackout = new ? { if isGoodnight { popToRoot() } else { endHush() } } : nil
        }
        .onAppear {
            controller.hidesHomeIndicator = theme.isNight || isHushed || isGoodnight
            viewModel.apply(settings: controller.settings)
            viewModel.handleSceneDidAppear()
            updateDrift()
        }
        .onDisappear {
            controller.hidesHomeIndicator = false
            controller.showsBlackout = false
            controller.endBlackout = nil
            viewModel.handleSceneDidDisappear()
            drift.update(active: false)
            controller.driftSteps = 0
        }
        .onChange(of: controller.settings) { _, new in viewModel.apply(settings: new) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.resumeFromBackground()
                updateDrift()
            } else {
                viewModel.pauseForBackground()
            }
        }
        // Pushed, not a system sheet, so it can't render light at night (CODESPEC 11.7).
        .navigationDestination(isPresented: Binding(get: { lessonTechnique != nil }, set: { if !$0 { lessonTechnique = nil } })) {
            let technique = lessonTechnique ?? .fullHouse
            LessonView(technique: technique == .hiddenSingleLine ? .hiddenSingleBox : technique)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gameView")
    }

    // MARK: - Header

    /// Round glass Back; the level and timer in the middle; a glass capsule with Night and More (CODESPEC 3.2).
    private func header(theme: PSPalette) -> some View {
        ZStack {
            TimerButton(clock: viewModel.clock, title: difficulty.displayName, theme: theme, showsTimer: viewModel.showTimer,
                        isPaused: viewModel.isPaused, isCompleted: viewModel.state.isCompleted, action: togglePause)
                .padding(.horizontal, 56)
            HStack(spacing: 0) {
                HeaderIconButton(theme: theme, symbol: "chevron.left", label: "Back", round: true) { dismiss() }
                    .accessibilityIdentifier("backButton")
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    HeaderIconButton(theme: theme, symbol: "moon", label: "Night") {
                        showsMenu = false
                        controller.showsNightSheet = true
                    }
                    .accessibilityIdentifier("nightButton")
                    HeaderIconButton(theme: theme, symbol: "ellipsis", label: "More") { showsMenu.toggle() }
                        .accessibilityIdentifier("moreButton")
                }
                .padding(.horizontal, 4)
                .frame(height: 44)
                .psGlass(theme, in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    // MARK: - Board

    @ViewBuilder
    private func boardArea(theme: PSPalette, side: CGFloat) -> some View {
        let isDone = viewModel.state.isCompleted
        ZStack {
            if viewModel.isPaused && !isDone {
                VStack(spacing: 14) {
                    Text("Paused")
                        .psFont(28, weight: .medium, design: .serif)
                        .foregroundStyle(theme.ink)
                    Button("Resume") { viewModel.resumeTimer() }
                        .buttonStyle(PSButtonStyle(theme: theme))
                }
                .frame(width: side, height: side)
                .background(RoundedRectangle(cornerRadius: 12).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.edge, lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pauseOverlay")
            } else {
                SudokuGridView(
                    cells: viewModel.state.cells,
                    // The finished board shows no selection (CODESPEC 3.2).
                    selectedCellID: viewModel.hint == nil && !isDone ? viewModel.selectedCellID : nil,
                    theme: theme,
                    highlight: viewModel.hintHighlight,
                    dimsOutsideFocus: false
                ) { viewModel.select(cell: $0) }
                    .frame(width: side, height: side)
                    // The finished board fades to 30% over 600 ms (CODESPEC 3.2); 150 ms with Reduce Motion.
                    .opacity(isDone ? 0.3 : 1)
                    .allowsHitTesting(!isDone)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: isDone) {
            techniques = []
            guard isDone else { return }
            let counts = await viewModel.techniquesNeeded()
            guard !Task.isCancelled else { return }
            techniques = counts.map(\.name)
        }
    }

    private var solvedSummary: String {
        let hints = viewModel.state.hints
        let hintText = hints == 0 ? "" : " · \(hints) hint\(hints == 1 ? "" : "s")"
        return "\(difficulty.displayName) · \(Self.timeString(viewModel.state.elapsedSeconds))\(hintText)"
    }

    /// What this solve counts for (Stats.recordCompletion; practice records nothing).
    private var solvedNote: String? {
        if viewModel.isPractice { return "Practice · not counted in stats" }
        if viewModel.state.usedReveal { return "Revealed · not counted in stats" }
        if viewModel.state.assisted { return "Assisted · counts for your streak, not best times" }
        return nil
    }

    /// A new puzzle at this level; imports and practice have none, so they go back.
    private func another() {
        if viewModel.state.puzzle.source == .imported || viewModel.isPractice {
            dismiss()
        } else {
            viewModel.handle(pendingAction: .newPuzzle)
        }
    }

    // MARK: - Below the board

    @ViewBuilder
    private func hintSlot(theme: PSPalette) -> some View {
        // At accessibility sizes the messages can outgrow the slot (small phone, several at once):
        // they scroll rather than clip. Not ViewThatFits: it hung layout in this slot.
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView { slotMessages(theme: theme).frame(maxWidth: .infinity).padding(.vertical, 4) }
        } else {
            slotMessages(theme: theme).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func slotMessages(theme: PSPalette) -> some View {
        VStack(spacing: 6) {
            if viewModel.state.hasContradiction && !viewModel.state.isCompleted && controller.settings.mistakes != .never {
                Text("Two of the same digit share a row, column or box.")
                    .foregroundStyle(theme.err)
                    .accessibilityIdentifier("contradictionWarning")
            }
            if let message = viewModel.checkMessage {
                Text(message).foregroundStyle(theme.ink2).accessibilityIdentifier("checkMessage")
                    .id(message) // a new result is a new view, so it is announced again
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: message) }
            } else if viewModel.inputMode == .candidate && !viewModel.state.isCompleted {
                Text("Notes on — digits go in as pencil marks").foregroundStyle(theme.ink3)
            }
            if viewModel.isStuck {
                Text("Stuck? Tap Coach to see the patterns on your board.")
                    .foregroundStyle(theme.ink2)
                    .accessibilityIdentifier("stuckNote")
            }
        }
        .psFont(13)
        .multilineTextAlignment(.center)
    }

    /// Hint; Next step while a hint is open; Show me / Apply in the coach; Coach once stuck.
    private var hintToolLabel: String {
        if let coach = viewModel.coach { return coach.revealed ? "Apply" : "Show me" }
        if viewModel.hint != nil { return "Next step" }
        return viewModel.isStuck ? "Coach" : "Hint"
    }

    private func coachCard(_ session: CoachSession, theme: PSPalette) -> some View {
        CoachCardView(
            session: session,
            names: controller.settings.notation,
            theme: theme,
            onBack: viewModel.coachBack,
            onForward: viewModel.coachForward,
            onDefinition: viewModel.coachToggleDefinition,
            onReveal: viewModel.coachReveal,
            onApply: viewModel.applyCoach,
            onLesson: { lessonTechnique = $0 },
            onClose: { viewModel.endHint() }
        )
        .disabled(viewModel.isPaused)
    }

    private func hintCard(_ session: HintSession, theme: PSPalette) -> some View {
        HintCardView(
            session: session,
            names: controller.settings.notation,
            theme: theme,
            onNext: viewModel.hintNext,
            onApply: viewModel.applyHint,
            onUndo: viewModel.canUndo ? { viewModel.undo() } : nil,
            onLesson: { lessonTechnique = $0 },
            onCoach: { viewModel.openCoach() },
            onClose: { viewModel.endHint() }
        )
        .disabled(viewModel.isPaused)
    }

    // MARK: - More menu, confirmation, Hush

    @ViewBuilder
    private func menu(theme: PSPalette) -> some View {
        if showsMenu {
            let isDone = viewModel.state.isCompleted
            ZStack(alignment: .topTrailing) {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { showsMenu = false }
                PopoverCard(theme: theme) {
                    // Scrolls when the rows do not fit (a short phone at the largest text sizes).
                    ViewThatFits(in: .vertical) {
                        menuRows(theme: theme, isDone: isDone)
                        ScrollView { menuRows(theme: theme, isDone: isDone) }
                    }
                }
                .frame(width: dynamicTypeSize.isAccessibilitySize ? 300 : 230)
                .accessibilityAction(.escape) { showsMenu = false }
                .padding(.top, 52)
                .padding(.trailing, 16)
                .padding(.bottom, 16)
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func menuRows(theme: PSPalette, isDone: Bool) -> some View {
        VStack(spacing: 0) {
            // With mistakes set to Never, Check would mark nothing, so it is not offered.
            let offersCheck = controller.settings.mistakes != .never
            let busy = isDone || viewModel.isPaused
            if offersCheck {
                MenuRow(theme: theme, title: "Check cell", showsDivider: false) { closeMenu(viewModel.checkCell) }
                    .disabled(busy || !viewModel.canCheckSelectedCell)
                    .accessibilityIdentifier("menu_checkCell")
                MenuRow(theme: theme, title: "Check puzzle") { closeMenu(viewModel.checkPuzzle) }
                    .disabled(busy)
                    .accessibilityIdentifier("menu_check")
            }
            // Revealing marks the solve as not counted, so the row says so.
            MenuRow(theme: theme, title: "Reveal cell", detail: "Not counted", showsDivider: offersCheck) {
                closeMenu(viewModel.revealCell)
            }
            .disabled(busy || !viewModel.canRevealSelectedCell)
            .accessibilityIdentifier("menu_revealCell")
            MenuRow(theme: theme, title: "Fill all notes") { closeMenu(viewModel.fillAllNotes) }
                .disabled(busy)
                .accessibilityIdentifier("menu_fillNotes")
            if viewModel.hasGeneratedNotes {
                MenuRow(theme: theme, title: "Clear generated notes") { closeMenu(viewModel.clearGeneratedNotes) }
                    .disabled(busy)
                    .accessibilityIdentifier("menu_clearGeneratedNotes")
            }
            MenuRow(theme: theme, title: "Restart puzzle") { closeMenu { viewModel.pendingAction = .reset } }
                .disabled(viewModel.isPaused)
                .accessibilityIdentifier("menu_restart")
            MenuRow(theme: theme, title: "Hush screen", detail: "2-finger tap") { closeMenu(hush) }
                .accessibilityIdentifier("menu_hush")
        }
    }

    private func closeMenu(_ action: () -> Void) {
        showsMenu = false
        action()
    }

    @ViewBuilder
    private func confirmation(theme: PSPalette) -> some View {
        if let action = viewModel.pendingAction {
            ConfirmPanel(theme: theme, title: action.title, message: action.message,
                         cancel: "Cancel", confirm: action.confirmLabel,
                         onCancel: { viewModel.pendingAction = nil }, onDismiss: { viewModel.pendingAction = nil },
                         onConfirm: { viewModel.handle(pendingAction: action) })
            .transition(.opacity)
        }
    }

    /// Hush: pause and go black. A two-finger tap anywhere, or the More menu.
    private func hush() {
        // The recognizer is on the window, so it also fires on the pushed lesson.
        // Not behind the Night sheet, a confirmation or the first-night screen, which sit above the game.
        guard !isHushed, !isGoodnight, lessonTechnique == nil, !controller.showsNightSheet,
              !controller.showsFirstNight, viewModel.pendingAction == nil else { return }
        showsMenu = false
        pausedForHush = !viewModel.isPaused && !viewModel.state.isCompleted
        if pausedForHush { viewModel.pauseTimer() }
        isHushed = true
    }

    /// The first-night screen covers the game: close the menu and the lesson, and hold the timer.
    private func firstNightChanged(_ shows: Bool) {
        if shows {
            showsMenu = false
            lessonTechnique = nil
            pausedForFirstNight = !viewModel.isPaused && !viewModel.state.isCompleted
            if pausedForFirstNight { viewModel.pauseTimer() }
        } else if pausedForFirstNight {
            pausedForFirstNight = false
            viewModel.resumeTimer()
        }
    }

    #if DEBUG
    /// UI tests only: a 3 s fade, so a test can tap while the blackout is still fading (issue #67).
    private static let hushFade = ProcessInfo.processInfo.arguments.contains("-uiTestSlowHushFade") ? 3.0 : 0.3
    #else
    private static let hushFade = 0.3
    #endif

    private func endHush() {
        isHushed = false
        if pausedForHush { viewModel.resumeTimer() }
        pausedForHush = false
    }

    private func togglePause() {
        if viewModel.isPaused { viewModel.resumeTimer() } else { viewModel.pauseTimer() }
    }

    static func timeString(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = (seconds % 3600) / 60, secs = seconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

// MARK: - Tool bar and keypad

extension GameView {
    /// The hint card's slot. `grows`: in the scrolling layout the card takes the height it needs. It fills the slot; the tools and keypad below keep their place.
    @ViewBuilder
    private func hintArea(theme: PSPalette, isDone: Bool, grows: Bool = false) -> some View {
        Group {
            if let coach = viewModel.coach, !isDone {
                coachCard(coach, theme: theme)
            } else if let session = viewModel.hint, !isDone {
                hintCard(session, theme: theme)
            } else {
                hintSlot(theme: theme)
            }
        }
        // At accessibility sizes the slot also takes the free room above the tools.
        .frame(minHeight: Self.hintSlotHeight, maxHeight: grows || dynamicTypeSize.isAccessibilitySize ? .infinity : Self.hintSlotHeight)
        .padding(.top, 10)
        .padding(.horizontal, 16)
    }

    /// The tool bar over the keypad, both glass, 8 pt apart (CODESPEC 3.2). In Notes mode the keypad
    /// gains a 1.5 pt accent outline.
    func bars(theme: PSPalette) -> some View {
        let isDone = viewModel.state.isCompleted
        let notesOn = viewModel.inputMode == .candidate
        let bar = RoundedRectangle(cornerRadius: 26)
        return VStack(spacing: 8) {
            tools(theme: theme)
                .frame(height: 52)
                .psGlass(theme, in: bar)
                .opacity(isDone ? 0.3 : 1)
            NumberPadView(theme: theme, remaining: viewModel.remaining, isNotesMode: notesOn) { digit in
                viewModel.setDigit(digit)
                if let message = viewModel.placedAnnouncement(digit) {
                    UIAccessibility.post(notification: .announcement, argument: message)
                }
            }
            .frame(height: 64)
            .psGlass(theme, in: bar)
            .overlay(bar.strokeBorder(theme.accent, lineWidth: 1.5).opacity(notesOn ? 1 : 0))
            .opacity(isDone || viewModel.isPaused ? 0.3 : 1) // disabled while paused, so it looks it
            .disabled(isDone || viewModel.isPaused)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: notesOn)
    }

    func tools(theme: PSPalette) -> some View {
        let notesOn = viewModel.inputMode == .candidate
        return HStack(spacing: 0) {
            ToolButton(theme: theme, symbol: "arrow.uturn.backward", label: "Undo") { viewModel.undo() }
                .disabled(!viewModel.canUndo)
                .accessibilityIdentifier("tool_undo")
            ToolButton(theme: theme, symbol: "eraser", label: "Erase") { viewModel.clearSelectedCell() }
                .accessibilityIdentifier("tool_erase")
            ToolButton(theme: theme, symbol: "pencil", label: notesOn ? "Notes on" : "Notes off", isActive: notesOn,
                       spokenLabel: "Notes") {
                viewModel.inputMode = notesOn ? .normal : .candidate
            }
            .accessibilityIdentifier("tool_notes")
            .accessibilityValue(notesOn ? "On" : "Off")
            ToolButton(theme: theme, symbol: "lightbulb", label: hintToolLabel,
                       isActive: viewModel.hint != nil || viewModel.coach != nil || viewModel.isStuck) { viewModel.hintTool() }
                .accessibilityIdentifier("tool_hint")
        }
        .disabled(viewModel.state.isCompleted || viewModel.isPaused)
    }
}

/// The header's level name and timer. Only this view observes the clock, so a tick redraws it alone.
private struct TimerButton: View {
    var clock: GameClock
    let title: String
    let theme: PSPalette
    let showsTimer: Bool
    let isPaused: Bool
    let isCompleted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .psFont(21, weight: .heavy, design: .serif)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                if showsTimer {
                    HStack(spacing: 4) {
                        // DM Sans has no tabular digits, so the time sits in a fixed "00:00" box and the
                        // centred title does not slide as it ticks.
                        ZStack(alignment: .leading) {
                            Text(clock.seconds < 3600 ? "00:00" : "0:00:00").hidden().accessibilityHidden(true)
                            Text(GameView.timeString(clock.seconds))
                                .accessibilityIdentifier("timerLabel")
                        }
                        if isPaused { Image(systemName: "pause.fill").psFont(11, weight: .semibold) }
                    }
                    .psFont(15, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(theme.ink2)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge) // the header is 44 pt tall
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isCompleted)
        .accessibilityIdentifier("timerToggle")
        .accessibilityLabel(isPaused ? "Resume timer" : "Pause timer")
        .accessibilityValue(showsTimer ? GameView.timeString(clock.seconds) : "")
    }
}

extension GameView {
    /// UI tests cannot resize a window, so this argument makes any window use the short-window layout.
    #if DEBUG
    private static let forcesScroll = ProcessInfo.processInfo.arguments.contains("-uiTestScrollLayout")
    #else
    private static let forcesScroll = false
    #endif
}
