import Foundation
import Observation

/// The live play time, published on its own so a tick redraws only the timer label, not the game
/// screen (issue 70). `GameState.elapsedSeconds` takes the time when the timer stops or the game saves.
@MainActor
@Observable
final class GameClock {
    var seconds = 0
}

@MainActor
@Observable
final class GameViewModel {
    /// Every change (a move, an undo) and every tick also refreshes `isStuck`.
    var state: GameState { didSet { updateStuck() } }
    let clock = GameClock()
    var selectedCellID: UUID?
    var inputMode: InputMode
    var showTimer: Bool
    /// The open hint, if any (CODESPEC 6.3.1).
    var hint: HintSession?
    /// What the last Check found, shown in the hint slot until the next move or hint (QA #49).
    var checkMessage: String?
    /// The open coach, if any (CODESPEC 6.3.3). Never open at the same time as `hint`.
    var coach: CoachSession?
    /// No correct placement for `stuckAfterSeconds` of play: the Hint tool offers the coach.
    var isStuck = false
    static let stuckAfterSeconds = 120
    /// Play time at the last correct placement (or when the coach last opened).
    @ObservationIgnored var progressSeconds = 0
    @ObservationIgnored var correctCount = 0
    @ObservationIgnored var progressPuzzleID: String?

    @ObservationIgnored var onCompletion: ((GameState) -> Void)?
    @ObservationIgnored var onNewGame: (() async -> GameState?)?
    @ObservationIgnored var onSave: ((GameState) -> Void)?
    /// Restart threw away this many seconds of an unfinished game; the played total keeps them.
    @ObservationIgnored var onTimeDiscarded: ((Int) -> Void)?
    /// Learning (CODESPEC 12.4): the player found a technique without a hint (technique, puzzle id).
    /// The move comes along so progress can credit each move of each puzzle once, across sessions.
    @ObservationIgnored var onTechniqueFound: (@MainActor (Technique, String, MasteryJudge.Move) -> Void)?
    /// A hint opened (technique if it shows one, the cells and digits it shows, puzzle id). The
    /// learning ledger records it at once, so no later edit can take it back (CODESPEC 12.4).
    @ObservationIgnored var onHintShown: ((Technique?, [CellDigit], String) -> Void)?
    /// Practice game from a lesson: not saved, no stats, no New Puzzle (CODESPEC 12.5).
    @ObservationIgnored var isPractice = false

    var pendingAction: PendingAction?
    private(set) var canUndo: Bool = false
    private(set) var isTimerRunning: Bool = false
    private(set) var isPaused: Bool = false
    /// True while a new puzzle is being generated; further New Puzzle requests are ignored.
    private(set) var isPreparingNewPuzzle = false

    enum PendingAction: Identifiable {
        case reset
        case revealPuzzle
        case newPuzzle

        var id: Int {
            switch self {
            case .reset: return 0
            case .revealPuzzle: return 1
            case .newPuzzle: return 2
            }
        }

        var title: String {
            switch self {
            case .reset: return "Restart puzzle?"
            case .revealPuzzle: return "Reveal entire puzzle?"
            case .newPuzzle: return "Start a new puzzle?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .reset: return "Restart"
            case .revealPuzzle: return "Reveal"
            case .newPuzzle: return "New puzzle"
            }
        }

        var message: String {
            switch self {
            case .reset:
                return "This clears your progress and timer for this puzzle."
            case .revealPuzzle:
                return "Revealing marks the puzzle as completed with reveals."
            case .newPuzzle:
                return "Current progress will be lost."
            }
        }
    }

    /// nonisolated(unsafe): only `deinit` touches it off the main actor, when nothing else can.
    @ObservationIgnored nonisolated(unsafe) private var timer: Timer?
    /// When the running stretch started; time since then is not in `state` yet. Nil while stopped.
    @ObservationIgnored private var runningSince: Date?
    /// The part of a second left over when the timer last stopped, carried into the next stretch.
    @ObservationIgnored private var carriedFraction: TimeInterval = 0
    /// The next timed autosave while the timer runs (a deadline, so a late tick can't skip one).
    @ObservationIgnored private var nextAutosave: Date?
    @ObservationIgnored private var isManuallyPaused = false
    @ObservationIgnored private var isBackgroundPaused = false
    /// False while the game screen is off screen (a pushed lesson): the timer never runs then.
    @ObservationIgnored private var isSceneVisible = true
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Delay before an edit is saved (CODESPEC 8: autosave every few seconds, debounced).
    @ObservationIgnored var autosaveDelayNanoseconds: UInt64 = 2_000_000_000
    private let autosaveInterval: TimeInterval = 10
    var settings: Settings
    private let validator: SudokuValidator
    private let timeProvider: TimeProvider
    let hintService: SudokuGeneratorService
    @ObservationIgnored private var undoStack: [GameState] = []
    @ObservationIgnored var hintRequestToken = 0

    init(state: GameState, settings: Settings, validator: SudokuValidator, timeProvider: TimeProvider, hintService: SudokuGeneratorService = SudokuGeneratorService()) {
        self.state = state
        self.settings = settings
        self.validator = validator
        self.timeProvider = timeProvider
        self.hintService = hintService
        self.inputMode = .normal
        self.showTimer = settings.showTimer
        clock.seconds = state.elapsedSeconds
    }

    deinit {
        timer?.invalidate()
    }

    func apply(settings newValue: Settings) {
        settings = newValue
        showTimer = newValue.showTimer
        if newValue.mistakes != .immediate {
            var newState = self.state
            let checkedWrong = newState.checkedWrong
            newState.cells = newState.cells.map { cell in
                var mutable = cell
                if !mutable.given {
                    mutable.isError = newValue.mistakes == .onCheck && checkedWrong.contains(cell.id) && cell.value != nil
                }
                return mutable
            }
            self.state = newState
        } else {
            updateAutoCheckHighlights()
        }
    }

    func handleSceneDidAppear() {
        isSceneVisible = true
        startTimerIfNeeded()
    }

    func handleSceneDidDisappear() {
        isSceneVisible = false
        hintRequestToken += 1 // a check still running must not open a hint on a screen the player left
        let elapsed = calculateAndStopTimer()
        var newState = self.state
        newState.elapsedSeconds += elapsed
        updateContradictionFlag(on: &newState)
        self.state = newState
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onSave?(self.stateForSave)
        }
    }

    func pauseTimer() {
        guard !state.isCompleted else { return }
        isManuallyPaused = true
        isPaused = true
        let elapsed = calculateAndStopTimer()
        if elapsed > 0 {
            var newState = self.state
            newState.elapsedSeconds += elapsed
            updateContradictionFlag(on: &newState)
            self.state = newState
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.onSave?(self.stateForSave)
        }
    }

    func resumeTimer() {
        isManuallyPaused = false
        isPaused = false
        startTimerIfNeeded()
    }

    /// Pauses quietly when the app leaves the foreground. Unlike a manual pause, no overlay is shown
    /// and the timer resumes on its own when the app is active again (CODESPEC 4, 11).
    func pauseForBackground() {
        guard !state.isCompleted, !isPaused, !isBackgroundPaused else { return }
        isBackgroundPaused = true
        let elapsed = calculateAndStopTimer()
        var newState = self.state
        newState.elapsedSeconds += elapsed
        self.state = newState
        saveNow()
    }

    func resumeFromBackground() {
        guard isBackgroundPaused else { return }
        isBackgroundPaused = false
        startTimerIfNeeded()
    }

    private func startTimerIfNeeded() {
        guard !state.isCompleted, timer == nil, !isManuallyPaused, !isBackgroundPaused, isSceneVisible else { return }
        let now = timeProvider.now()
        runningSince = now.addingTimeInterval(-carriedFraction)
        carriedFraction = 0
        nextAutosave = now.addingTimeInterval(autosaveInterval)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { await self?.tick() }
        }
        self.timer = timer
        isTimerRunning = true
        isPaused = false
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Stops the timer and returns the whole seconds of the stretch that just ended (not yet in `state`).
    private func calculateAndStopTimer() -> Int {
        var whole = 0
        if let start = runningSince { // already stopped: keep the carried part second
            let running = max(0, timeProvider.now().timeIntervalSince(start))
            whole = Int(running)
            carriedFraction = running - Double(whole)
        }
        runningSince = nil
        nextAutosave = nil
        timer?.invalidate()
        timer = nil
        isTimerRunning = false
        return whole
    }

    /// Whole seconds of play now, including the running stretch.
    var liveSeconds: Int {
        state.elapsedSeconds + Int(max(0, runningSince.map { timeProvider.now().timeIntervalSince($0) } ?? 0))
    }

    /// `state` with the running stretch counted, for saving.
    private var stateForSave: GameState {
        var current = state
        current.elapsedSeconds = liveSeconds
        return current
    }

    /// Adds to every empty cell's notes the digits its row, column and box still allow, keeping the
    /// player's own notes; the added ones are marked generated. One Undo reverts it.
    func fillAllNotes() {
        guard !state.isCompleted else { return }
        recordUndoPoint()
        var newState = state
        let valueAt = Dictionary(uniqueKeysWithValues: newState.cells.map { ($0.index, $0.value) })
        for idx in newState.cells.indices where newState.cells[idx].value == nil {
            let seen = Set(Board.peers[newState.cells[idx].index].compactMap { valueAt[$0] ?? nil })
            let allowed = Set(1...9).subtracting(seen)
            let cell = newState.cells[idx]
            // Earlier generated notes stay generated even when a peer now holds the digit, so Clear still
            // removes them; only the player's own notes are never tagged.
            let generated = cell.generatedCandidates.union(allowed.subtracting(cell.candidates))
            newState.cells[idx].candidates.formUnion(allowed)
            newState.cells[idx].generatedCandidates = generated
        }
        state = newState
        endHint()
        updateCanUndo()
        scheduleSave()
    }

    /// True when any cell has notes Fill all notes added.
    var hasGeneratedNotes: Bool { state.cells.contains { !$0.generatedCandidates.isEmpty } }

    /// Removes the notes Fill all notes added and keeps the player's own. One Undo reverts it.
    func clearGeneratedNotes() {
        guard hasGeneratedNotes else { return }
        recordUndoPoint()
        var newState = state
        for idx in newState.cells.indices {
            newState.cells[idx].candidates.subtract(newState.cells[idx].generatedCandidates)
        }
        state = newState
        endHint()
        updateCanUndo()
        scheduleSave()
    }

    /// The selected cell holds a digit the player entered, so Check cell has something to check.
    var canCheckSelectedCell: Bool {
        guard settings.mistakes != .never, let cell = state.cells.first(where: { $0.id == selectedCellID }) else { return false }
        return !cell.given && !cell.isRevealed && cell.value != nil
    }

    /// The selected cell is the player's to fill, so Reveal cell can show its answer.
    var canRevealSelectedCell: Bool {
        guard let cell = state.cells.first(where: { $0.id == selectedCellID }) else { return false }
        return !cell.given && !cell.isRevealed
    }

    /// Tapping a cell closes an open hint: the card hides the selection, so typing must not go
    /// into a cell the player cannot see.
    func select(cell: SudokuCell) {
        endHint()
        guard !cell.given else {
            selectedCellID = cell.id
            return
        }
        selectedCellID = cell.id
    }

    func clearSelectedCell() {
        guard let cellID = selectedCellID, let index = state.cells.firstIndex(where: { $0.id == cellID }) else { return }
        guard !state.cells[index].given, !state.cells[index].isRevealed else { return }
        recordUndoPoint()
        
        var newState = self.state
        newState.cells[index].value = nil
        newState.cells[index].candidates.removeAll()
        newState.cells[index].isError = false
        newState.checkedWrong.remove(cellID)
        newState.cells[index].isVerifiedCorrect = false
        self.state = newState
        endHint()
        
        updateAutoCheckHighlights()
        scheduleSave()
    }

    func setDigit(_ digit: Int) {
        guard (1...9).contains(digit), let cellID = selectedCellID, let index = state.cells.firstIndex(where: { $0.id == cellID }) else { return }
        guard !state.cells[index].given, !state.cells[index].isRevealed else { return }
        let before = SolverBoard(cells: state.cells)
        let cellIndex = state.cells[index].index
        let removesNote = inputMode == .candidate && state.cells[index].candidates.contains(digit)
        recordUndoPoint()
        defer {
            if inputMode == .normal {
                judgeMove(.placed(cell: cellIndex, digit: digit), before: before)
            } else if removesNote {
                judgeMove(.removedCandidate(cell: cellIndex, digit: digit), before: before)
            }
        }

        var newState = self.state
        switch inputMode {
        case .normal:
            newState.cells[index].value = digit
            newState.cells[index].candidates.removeAll()
            newState.cells[index].isError = false
            newState.checkedWrong.remove(cellID)
            newState.cells[index].isVerifiedCorrect = false
            if settings.tidyNotes {
                newState.cells = removeCandidate(digit, relatedTo: newState.cells[index], from: newState.cells)
            }
            self.state = newState
            endHint()
            updateAutoCheckHighlights()
            checkIfSolved()
            updateCanUndo()
                scheduleSave()
        case .candidate:
            if newState.cells[index].candidates.contains(digit) {
                newState.cells[index].candidates.remove(digit)
            } else {
                newState.cells[index].candidates.insert(digit)
            }
            self.state = newState
            endHint()
            updateAutoCheckHighlights()
            updateCanUndo()
                scheduleSave()
        }
    }

    /// What VoiceOver says after a key press places a digit: "7 placed, row 3, column 4". Nil for notes.
    func placedAnnouncement(_ digit: Int) -> String? {
        guard inputMode == .normal, let cell = state.cells.first(where: { $0.id == selectedCellID }),
              !cell.given, !cell.isRevealed, cell.value == digit else { return nil }
        return "\(digit) placed, row \(cell.row + 1), column \(cell.col + 1)"
    }

    /// Check marks nothing when mistakes are set to Never (CODESPEC 7.3); the hint still finds them.
    func checkCell() {
        guard settings.mistakes != .never,
              let cellID = selectedCellID, let index = state.cells.firstIndex(where: { $0.id == cellID }) else { return }
        // Ignore givens and empty cells
        guard !state.cells[index].given, let value = state.cells[index].value else { return }

        var newState = self.state
        // Toggle off a green "correct" mark. A wrong value is never un-flagged by Check (CODESPEC 6.1).
        if newState.cells[index].isVerifiedCorrect {
            newState.cells[index].isVerifiedCorrect = false
            self.state = newState
            return
        }
        alignImportedSolution(&newState)

        let cell = newState.cells[index]
        if validator.isCorrect(value: value, row: cell.row, col: cell.col, solution: newState.puzzle.solutionGrid) {
            newState.cells[index].isError = false
            newState.cells[index].isVerifiedCorrect = true
            newState.checkedWrong.remove(cell.id)
        } else {
            newState.cells[index].isError = true
            newState.cells[index].isVerifiedCorrect = false
            newState.checkedWrong.insert(cell.id)
        }
        updateContradictionFlag(on: &newState)
        self.state = newState
    }

    func checkPuzzle() {
        guard settings.mistakes != .never else { return }
        endHint() // the result shows in the hint slot, so an open hint closes first
        var newState = self.state
        // A second tap with nothing new to check hides the green "correct" marks. Any unchecked entry
        // is checked instead, so new mistakes are never skipped. Wrong values stay flagged (CODESPEC 6.2).
        let filled = newState.cells.filter { !$0.given && $0.value != nil }
        let allChecked = !filled.isEmpty && filled.allSatisfy { $0.isVerifiedCorrect || newState.checkedWrong.contains($0.id) }
        if allChecked && newState.cells.contains(where: { $0.isVerifiedCorrect }) {
            for idx in newState.cells.indices {
                newState.cells[idx].isVerifiedCorrect = false
            }
            self.state = newState
            showCheckResult()
            return
        }
        alignImportedSolution(&newState)

        // Otherwise, perform check across all non-given cells with values
        for idx in newState.cells.indices {
            guard !newState.cells[idx].given, let value = newState.cells[idx].value else { continue }
            let cell = newState.cells[idx]
            if validator.isCorrect(value: value, row: cell.row, col: cell.col, solution: newState.puzzle.solutionGrid) {
                newState.cells[idx].isError = false
                newState.cells[idx].isVerifiedCorrect = true
                newState.checkedWrong.remove(cell.id)
            } else {
                newState.cells[idx].isError = true
                newState.cells[idx].isVerifiedCorrect = false
                newState.checkedWrong.insert(cell.id)
            }
        }
        updateContradictionFlag(on: &newState)
        self.state = newState
        showCheckResult()
    }

    /// The hint slot's one-line Check result (CODESPEC 6.2).
    private func showCheckResult() {
        let wrong = state.cells.filter { !$0.given && $0.value != nil && $0.isError }.count
        checkMessage = wrong == 0 ? "No mistakes so far." : "\(wrong) wrong digit\(wrong == 1 ? "" : "s"), marked with a bar."
    }

    func revealCell() {
        endHint()
        guard let cellID = selectedCellID, let index = state.cells.firstIndex(where: { $0.id == cellID }) else { return }
        revealCell(at: index, markUsedReveal: true)
    }

    private func revealCell(at index: Int, markUsedReveal: Bool) {
        guard index < state.cells.count else { return }
        guard !state.cells[index].given && !state.cells[index].isRevealed else { return }
        recordUndoPoint()

        var newState = self.state
        alignImportedSolution(&newState)
        if let value = validator.solutionValue(row: newState.cells[index].row, col: newState.cells[index].col, solution: newState.puzzle.solutionGrid) {
            newState.cells[index].value = value
            newState.cells[index].isRevealed = true
            newState.checkedWrong.remove(newState.cells[index].id)
            newState.cells[index].candidates.removeAll()
            if markUsedReveal {
                newState.usedReveal = true
            }
            newState.cells[index].isVerifiedCorrect = false
            self.state = newState
            
            updateAutoCheckHighlights()
            checkIfSolved()
            updateCanUndo()
                scheduleSave()
        }
    }

    func revealPuzzle() {
        endHint()
        guard !state.isCompleted else { return }
        recordUndoPoint()
        var newState = self.state
        alignImportedSolution(&newState)
        for idx in newState.cells.indices {
            if let value = validator.solutionValue(row: newState.cells[idx].row, col: newState.cells[idx].col, solution: newState.puzzle.solutionGrid) {
                newState.cells[idx].value = value
                newState.cells[idx].isRevealed = true
                newState.cells[idx].candidates.removeAll()
                newState.cells[idx].isError = false
                newState.cells[idx].isVerifiedCorrect = false
            }
        }
        newState.usedReveal = true
        newState.hasContradiction = false
        
        // Handle completion
        newState.isCompleted = true
        let elapsed = calculateAndStopTimer()
        newState.elapsedSeconds += elapsed
        
        self.state = newState
        updateCanUndo()
        reportCompletion(newState)
    }

    func resetPuzzle() {
        let discarded = state.elapsedSeconds + calculateAndStopTimer()
        carriedFraction = 0
        if !state.isCompleted, discarded > 0 { onTimeDiscarded?(discarded) }
        var newState = self.state
        newState.resetToInitial(now: timeProvider.now())
        newState.elapsedSeconds = 0
        newState.usedReveal = false
        newState.isCompleted = false
        newState.hasContradiction = false
        newState.cells = newState.cells.map { cell in
            var mutable = cell
            mutable.isError = false
            mutable.candidates.removeAll()
            mutable.isVerifiedCorrect = false
            return mutable
        }
        
        self.state = newState
        self.inputMode = .normal
        self.selectedCellID = nil
        hint = nil // the old board's hint no longer applies
        checkMessage = nil
        coach = nil
        undoStack.removeAll()
        updateCanUndo()
        startTimerIfNeeded()
        saveNow()
    }

    /// Digits still to place, 9 minus those on the board (the keypad counts).
    var remaining: [Int: Int] {
        var left = Dictionary(uniqueKeysWithValues: (1...9).map { ($0, 9) })
        for case let value? in state.cells.map(\.value) where left[value] != nil { left[value]! -= 1 }
        return left
    }

    func load(state newState: GameState) {
        _ = calculateAndStopTimer()
        carriedFraction = 0

        var finalState = newState
        finalState.checkedWrong = []
        finalState.cells = finalState.cells.map { cell in
            var mutable = cell
            if !mutable.given {
                mutable.isVerifiedCorrect = false
                mutable.isError = false
            }
            return mutable
        }
        
        self.state = finalState
        self.selectedCellID = nil
        self.inputMode = .normal
        self.showTimer = settings.showTimer
        hint = nil // the old board's hint no longer applies
        checkMessage = nil
        coach = nil
        undoStack.removeAll()
        isTimerRunning = false
        isManuallyPaused = false
        isBackgroundPaused = false
        isPaused = false
        updateCanUndo()
        updateAutoCheckHighlights()
        
        if !finalState.isCompleted {
            startTimerIfNeeded()
        }
    }

    func handle(pendingAction: PendingAction) {
        let action = pendingAction
        self.pendingAction = nil

        if case .newPuzzle = action {
            guard !isPreparingNewPuzzle else { return }
            isPreparingNewPuzzle = true
        }
        Task { @MainActor in
            switch action {
            case .newPuzzle:
                if let newState = await self.onNewGame?() {
                    self.load(state: newState)
                }
                self.hint = nil
                self.coach = nil
                self.isPreparingNewPuzzle = false
            case .reset:
                self.resetPuzzle()
            case .revealPuzzle:
                self.revealPuzzle()
            }
        }
    }

    func undo() {
        guard canUndo else { return }
        var previous = undoStack.removeLast()
        // Undo restores the board, not the clock or the fact that a reveal happened.
        previous.elapsedSeconds = state.elapsedSeconds
        previous.usedReveal = previous.usedReveal || state.usedReveal
        previous.assisted = previous.assisted || state.assisted
        previous.hintLog = state.hintLog
        state = previous
        selectedCellID = nil
        endHint()
        pendingAction = nil
        updateAutoCheckHighlights()
        updateCanUndo()
        scheduleSave()
    }

    // MARK: - Undo tracking

    func recordUndoPoint() {
        guard !state.isCompleted else { return }
        undoStack.append(state)
        updateCanUndo()
    }

    func updateCanUndo() {
        canUndo = !undoStack.isEmpty && !state.isCompleted
    }

    func updateAutoCheckHighlights() {
        var newState = self.state
        let conflicts = validator.conflictingIndices(in: newState.cells, autoCheckMistakes: settings.mistakes == .immediate)
        for idx in newState.cells.indices {
            if conflicts.contains(newState.cells[idx].id) {
                newState.cells[idx].isError = true
                newState.cells[idx].isVerifiedCorrect = false
            } else if !newState.cells[idx].given {
                let cell = newState.cells[idx]
                newState.cells[idx].isError = settings.mistakes != .never && newState.checkedWrong.contains(cell.id) && cell.value != nil
            }
        }
        updateContradictionFlag(on: &newState)
        self.state = newState
        updateCanUndo()
    }

    func checkIfSolved() {
        guard state.cells.allSatisfy({ $0.value != nil || $0.given }) else { return }
        var newState = self.state
        alignImportedSolution(&newState)
        if validator.isSolved(cells: newState.cells, solution: newState.puzzle.solutionGrid) {
        newState.isCompleted = true
        let elapsed = calculateAndStopTimer()
        newState.elapsedSeconds += elapsed

        isPaused = false
        isManuallyPaused = false
        
        self.state = newState
        updateCanUndo()
        reportCompletion(newState)
    }
    }

    /// Reports completion right away, so stats get this exact state and a later reset or new game
    /// is saved after it (a delayed report could overwrite newer progress).
    /// The app records stats unless `completed.counted` (a restarted solve); then it is counted.
    private func reportCompletion(_ completed: GameState) {
        saveTask?.cancel()
        onCompletion?(completed)
        if !completed.usedReveal { state.counted = true } // a revealed solve never reached the stats
    }

    // MARK: - Autosave

    func scheduleSave() {
        saveTask?.cancel()
        let delay = autosaveDelayNanoseconds
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        onSave?(stateForSave)
    }

    private func updateContradictionFlag(on state: inout GameState) {
        state.hasContradiction = Board.hasContradiction(Board.from(cells: state.cells))
    }

    /// One timer tick: refreshes the clock and the stuck check, and saves when the autosave deadline
    /// has passed. It never changes `state`, so the game screen doesn't redraw. Internal for tests.
    func tick() async {
        guard runningSince != nil else { return }
        updateStuck()
        if let deadline = nextAutosave, timeProvider.now() >= deadline {
            nextAutosave = timeProvider.now().addingTimeInterval(autosaveInterval)
            onSave?(stateForSave)
        }
    }

    /// The Solved screen's greeting: morning from 5, afternoon from 12, evening from 17, night from 21.
    static func greeting(at date: Date = Date(), calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: return "Good morning"
        case 12..<17: return "Good afternoon"
        case 17..<21: return "Good evening"
        default: return "Good night"
        }
    }

    /// The Solved summary's technique counts (`LogicalSolver.techniquesNeeded`), off the main thread.
    func techniquesNeeded() async -> [(name: String, count: Int)] {
        let puzzle = state.puzzle
        return await Task.detached(priority: .userInitiated) { LogicalSolver.techniquesNeeded(for: puzzle) }.value
    }
}

