import Foundation

extension GameViewModel {
    func removeCandidate(_ digit: Int, relatedTo cell: SudokuCell, from cells: [SudokuCell]) -> [SudokuCell] {
        var newCells = cells
        for idx in newCells.indices where Board.peers[cell.index].contains(newCells[idx].index) {
            newCells[idx].candidates.remove(digit)
        }
        return newCells
    }

    /// Imported puzzles may have several solutions (BYOS.md). If the player's entries differ from the
    /// stored answer but still lead to a solution, adopt that solution. Returns false if they cannot.
    @discardableResult
    func alignImportedSolution(_ state: inout GameState) -> Bool {
        Self.align(&state, using: hintService)
    }

    nonisolated private static func align(_ state: inout GameState, using service: SudokuGeneratorService) -> Bool {
        guard state.puzzle.source == .imported else { return true }
        let answer = state.puzzle.solutionGrid.sudokuDigits
        let differs = state.cells.contains { cell in
            guard let value = cell.value, !cell.given else { return false }
            return answer.count == 81 && answer[cell.row * 9 + cell.col] != value
        }
        guard differs else { return true }
        let grid = state.cells.map { String($0.value ?? 0) }.joined()
        guard let solution = service.solve(initialGrid: grid) else { return false }
        state.puzzle = state.puzzle.withSolution(solution)
        return true
    }
}

// MARK: - Hint ladder (CODESPEC 6.3.1)

extension GameViewModel {
    var hintHighlight: HintHighlight { coach?.highlight ?? hint?.highlight ?? HintHighlight() }

    /// Opens a hint: a mistake check first, then the simplest technique on the player's board.
    func requestHint() {
        guard !state.isCompleted else { return }
        endHint()
        let target = revealTarget() // read before the selection clears: a no-step hint fills the selected cell
        selectedCellID = nil // the card hides the selection; the keypad must not type into it
        let snapshot = state
        let service = hintService
        hintRequestToken += 1
        let token = hintRequestToken
        guard snapshot.puzzle.source == .imported else { // only imports can need full solves; generated boards answer at once
            return showHint(Self.checkBoard(snapshot, using: service), target: target)
        }
        // An import's mistake check can run several solves: keep them off the main thread, as judgeMove does.
        Task {
            let checked = await Task.detached(priority: .userInitiated) { Self.checkBoard(snapshot, using: service) }.value
            // A move or a newer request since the tap makes this answer stale.
            guard token == hintRequestToken, state.cells == snapshot.cells else { return }
            showHint(checked, target: target)
        }
    }

    /// Aligns an import's answer with the entries, then looks for a mistake.
    nonisolated private static func checkBoard(
        _ state: GameState, using service: SudokuGeneratorService
    ) -> (state: GameState, entriesFit: Bool, mistake: (cell: Int, kind: HintSession.MistakeKind)?) {
        var aligned = state
        let fits = align(&aligned, using: service)
        return (aligned, fits, fits ? firstMistake(in: aligned, using: service) : nil)
    }

    private func showHint(
        _ checked: (state: GameState, entriesFit: Bool, mistake: (cell: Int, kind: HintSession.MistakeKind)?), target: Int?
    ) {
        state.puzzle = checked.state.puzzle // the check only changes the answer; time and flags may have moved on
        if !checked.entriesFit {
            // TODO(phase 4): with hasUniqueSolution, a unique import can point at the wrong digit like a generated puzzle.
            hint = HintSession(content: .mistake(cell: nil, kind: .entriesConflict))
        } else if let mistake = checked.mistake {
            hint = HintSession(content: .mistake(cell: mistake.cell, kind: mistake.kind))
        } else {
            let board = SolverBoard(cells: state.cells)
            if let step = LogicalSolver(allowsUniqueness: state.puzzle.isUnique).nextHintStep(board) {
                hint = HintSession(content: .step(step, board: board))
                onHintShown?(step.technique, step.placements + step.eliminations, state.puzzle.id)
            } else {
                let cell = target
                if let cell, let digit = solutionDigit(at: cell) {
                    onHintShown?(nil, [CellDigit(cell: cell, digit: digit)], state.puzzle.id)
                }
                hint = HintSession(content: .noStep(cell: cell, digit: cell.flatMap { solutionDigit(at: $0) }))
            }
        }
    }

    /// Steps 1 → 2 → 3. Free: nothing on the board or in stats changes.
    func hintNext() {
        hint?.next()
    }

    /// The Hint tool: opens a hint, then reads "Next step" and does what the card's button does.
    /// A card with no action (no step, or clashing entries with nothing to undo) just closes.
    func hintTool() {
        if coach != nil { return coachTool() }
        guard let session = hint else { return isStuck ? openCoach() : requestHint() }
        if session.canGoNext {
            hintNext()
        } else if session.canApply {
            applyHint()
        } else if session.offersUndo && canUndo {
            undo()
        } else {
            endHint()
        }
    }

    /// Step 3's action, as one undoable edit. Placing or removing marks the solve assisted; clearing a
    /// mistake does not. Eliminations in cells without notes write the cell's candidates first, so the
    /// deduction is kept and the next hint moves on.
    func applyHint() {
        guard let session = hint, session.canApply else { return }
        recordUndoPoint()
        var newState = state
        let indexOf = Dictionary(uniqueKeysWithValues: newState.cells.indices.map { (newState.cells[$0].index, $0) })
        var placements: [CellDigit] = []
        var focusCell: Int?
        switch session.content {
        case let .step(step, board):
            Self.remove(step.eliminations, from: &newState, indexOf: indexOf, board: board)
            placements = step.placements
            focusCell = step.target?.cell
            newState.assisted = true
        case let .noStep(cell?, digit?):
            placements = [CellDigit(cell: cell, digit: digit)]
            focusCell = cell
            newState.assisted = true
        case let .mistake(cell?, kind):
            guard let index = indexOf[cell] else { break }
            if case .wrongDigit = kind { newState.cells[index].value = nil }
            newState.cells[index].candidates.removeAll()
            clearMarks(at: index, in: &newState)
            focusCell = cell
        default:
            break
        }
        place(placements, in: &newState, indexOf: indexOf)
        state = newState
        endHint(applied: true)
        if let focusCell { selectedCellID = cellID(at: focusCell) }
        updateAutoCheckHighlights()
        checkIfSolved()
        updateCanUndo()
        scheduleSave()
    }

    /// Removes candidates. A cell without notes gets the board's candidates first, so the removal is kept.
    private static func remove(_ eliminations: [CellDigit], from state: inout GameState, indexOf: [Int: Int], board: SolverBoard) {
        for elimination in eliminations {
            guard let index = indexOf[elimination.cell], state.cells[index].value == nil else { continue }
            if state.cells[index].candidates.isEmpty {
                state.cells[index].candidates = Set(SolverBoard.digits(in: board.candidates[elimination.cell]))
            }
            state.cells[index].candidates.remove(elimination.digit)
        }
    }

    private func place(_ placements: [CellDigit], in state: inout GameState, indexOf: [Int: Int]) {
        for placement in placements {
            guard let index = indexOf[placement.cell], state.cells[index].value == nil else { continue }
            state.cells[index].value = placement.digit
            state.cells[index].candidates.removeAll()
            clearMarks(at: index, in: &state)
            if settings.tidyNotes {
                state.cells = removeCandidate(placement.digit, relatedTo: state.cells[index], from: state.cells)
            }
        }
    }

    private func clearMarks(at index: Int, in state: inout GameState) {
        state.cells[index].isError = false
        state.cells[index].isVerifiedCorrect = false
        state.checkedWrong.remove(state.cells[index].id)
    }

    /// Reports the technique a correct manual move shows (CODESPEC 12.4). Runs the detectors off the
    /// main thread. Moves from the hint card never get here (`applyHint`). The learning ledger then
    /// drops hinted and already-credited moves.
    func judgeMove(_ move: MasteryJudge.Move, before board: SolverBoard) {
        // No credit while the board has a mistake: a wrong digit can make a "single" that only looks found.
        guard let onTechniqueFound else { return }
        let solution = state.puzzle.solutionGrid.sudokuDigits
        guard solution.count == 81 else { return }
        // Cheap check first: the move itself must be right.
        switch move {
        case let .placed(cell, digit):
            guard solution[cell] == digit else { return }
        case let .removedCandidate(cell, digit):
            guard solution[cell] != digit else { return }
        }
        guard firstMistake() == nil else { return }
        let unique = state.puzzle.isUnique
        let puzzleID = state.puzzle.id
        Task {
            let technique = await Task.detached(priority: .utility) {
                MasteryJudge.technique(for: move, on: board, allowsUniqueness: unique)
            }.value
            // The puzzle id was taken with the move, so a credit never lands on a puzzle loaded since.
            if let technique { onTechniqueFound(technique, puzzleID, move) }
        }
    }

    /// Closes the open hint or coach and records it in the hint log. A coach counts as a hint only
    /// once its move was shown.
    func endHint(applied: Bool = false) {
        hintRequestToken += 1 // a check still running for an earlier tap must not open a card now
        checkMessage = nil // any move, selection or hint ends the Check message
        if let coach {
            self.coach = nil
            logRevealed(coach.revealedSteps)
        }
        guard let session = hint else { return }
        hint = nil
        let name: String
        switch session.content {
        case .mistake: name = "mistake"
        case .step(let step, _): name = step.technique.rawValue
        case .noStep: name = "noStep"
        }
        state.hintLog.append(HintLogEntry(technique: name, deepestRung: session.deepestLevel, applied: applied))
    }

    /// Checked before any technique: a wrong digit, or notes that leave out the cell's digit. Empty cells without notes
    /// and stale notes (digits already placed in a peer) are never mistakes.
    func firstMistake() -> (cell: Int, kind: HintSession.MistakeKind)? {
        Self.firstMistake(in: state, using: hintService)
    }

    nonisolated private static func firstMistake(
        in state: GameState, using service: SudokuGeneratorService
    ) -> (cell: Int, kind: HintSession.MistakeKind)? {
        let solution = state.puzzle.solutionGrid.sudokuDigits
        guard solution.count == 81 else { return nil }
        let cells = state.cells.sorted { $0.index < $1.index }
        if let wrong = cells.first(where: { !$0.given && $0.value != nil && $0.value != solution[$0.index] }) {
            let digit = wrong.value ?? 0
            // Prefer a clash whose digit is right, so the step-3 text never vouches for another mistake.
            let clashes = SolverBoard.peers[wrong.index].filter { cells[$0].value == digit }
            let clash = clashes.first { solution[$0] == digit } ?? clashes.first
            return (wrong.index, .wrongDigit(digit, clash: clash))
        }
        let suspects = cells.filter { $0.value == nil && !$0.candidates.isEmpty && !$0.candidates.contains(solution[$0.index]) }
        // An import may have several solutions: a note is only wrong if none of its digits can work.
        let missing = state.puzzle.source == .imported ? suspects.first { !anyNoteCanWork(in: $0, of: state, using: service) } : suspects.first
        return missing.map { ($0.index, .missingNote) }
    }

    nonisolated private static func anyNoteCanWork(in cell: SudokuCell, of state: GameState, using service: SudokuGeneratorService) -> Bool {
        var grid = state.cells.sorted { $0.index < $1.index }.map { $0.value ?? 0 }
        return cell.candidates.contains { digit in
            grid[cell.index] = digit
            return service.solve(initialGrid: grid.map(String.init).joined()) != nil
        }
    }

    /// The cell Reveal would fill: the selected empty cell, else the first empty cell.
    private func revealTarget() -> Int? {
        if let id = selectedCellID, let cell = state.cells.first(where: { $0.id == id }), cell.value == nil { return cell.index }
        return state.cells.filter { $0.value == nil }.map(\.index).min()
    }

    private func solutionDigit(at cell: Int) -> Int? {
        let solution = state.puzzle.solutionGrid.sudokuDigits
        return solution.count == 81 ? solution[cell] : nil
    }

    private func cellID(at index: Int) -> UUID? {
        state.cells.first { $0.index == index }?.id
    }
}

// MARK: - Coach (CODESPEC 6.3.3)

extension GameViewModel {
    /// Opens the coach on the player's board. Mistakes come first, as with a hint, since patterns on a
    /// wrong board would mislead; with nothing to teach it falls back to the hint.
    func openCoach() {
        guard !state.isCompleted else { return }
        endHint()
        resetStuck()
        var aligned = state
        let entriesFit = alignImportedSolution(&aligned)
        state = aligned
        let board = SolverBoard(cells: state.cells)
        let patterns = LogicalSolver(allowsUniqueness: state.puzzle.isUnique).patterns(board)
        guard entriesFit, firstMistake() == nil, let session = CoachSession(board: board, patterns: patterns) else {
            return requestHint()
        }
        selectedCellID = nil // the card hides the selection; the keypad must not type into it
        coach = session
    }

    func coachForward() { coach?.forward() }
    func coachBack() { coach?.back() }
    func coachToggleDefinition() { coach?.toggleDefinition() }

    /// "Show me": the move appears on the board. From here the player didn't find it alone, so the
    /// learning ledger hears about it like a hint.
    func coachReveal() {
        guard let session = coach, !session.revealed else { return }
        coach?.reveal()
        let step = session.current
        onHintShown?(step.technique, step.placements + step.eliminations, state.puzzle.id)
    }

    /// Applies the revealed move, as the hint's step 3 does (assisted).
    func applyCoach() {
        guard let session = coach, session.revealed else { return }
        coach = nil
        logRevealed(session.revealedSteps.filter { $0 != session.current }) // the applied one logs itself
        hint = session.hint
        applyHint()
    }

    /// One hint per pattern the player revealed (CODESPEC 6.3.3), even if they paged away from it.
    private func logRevealed(_ steps: [TechniqueStep]) {
        for step in steps {
            state.hintLog.append(HintLogEntry(technique: step.technique.rawValue, deepestRung: HintSession.stepCount, applied: false))
        }
    }

    /// The Hint tool while the coach is open: Show me, then Apply.
    private func coachTool() {
        guard let session = coach else { return }
        session.revealed ? applyCoach() : coachReveal()
    }

    /// Stuck: no new correct digit for `stuckAfterSeconds` of play (pauses don't count). Runs on every
    /// state change, so a move between timer ticks counts at once.
    func updateStuck() {
        let solution = state.puzzle.solutionGrid.sudokuDigits
        let correct = state.cells.filter { cell in
            guard !cell.given, let value = cell.value else { return false }
            return solution.count == 81 ? solution[cell.index] == value : true
        }.count
        // Play time now: the saved seconds plus the stretch the timer is running (a move can land between ticks).
        let played = liveSeconds
        if clock.seconds != played { clock.seconds = played }
        // A new correct digit (also after an undo or erase), another puzzle, or a restart (the clock went
        // back) starts the count again.
        if correct > correctCount || state.puzzle.id != progressPuzzleID || played < progressSeconds {
            progressSeconds = played
            progressPuzzleID = state.puzzle.id
        }
        correctCount = correct
        let stuck = settings.coachWhenStuck && !state.isCompleted && played - progressSeconds >= Self.stuckAfterSeconds
        if stuck != isStuck { isStuck = stuck }
    }

    private func resetStuck() {
        progressSeconds = liveSeconds
        if isStuck { isStuck = false }
    }
}
