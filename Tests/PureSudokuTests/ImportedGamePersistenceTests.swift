import XCTest
@testable import PureSudoku

final class ImportedGamePersistenceTests: XCTestCase {
    func testImportedGamesRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = PersistenceManager(directory: directory)
        let state = TestData.newGameState()
        let imported = ImportedGame(gameState: state)
        try manager.save([imported], to: "imported_games.json")
        let loaded = try manager.load([ImportedGame].self, from: "imported_games.json")
        XCTAssertEqual(loaded?.count, 1)
        XCTAssertEqual(loaded?.first?.id, imported.id)
    }

    // MARK: - Decoded saves are checked (a bad value throws, so the file is set aside)

    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: Data(text.utf8))
    }

    func testCellOutsideTheGridFailsToDecode() throws {
        let good = try json(SudokuCell(row: 3, col: 4, given: false, value: 5))
        XCTAssertNoThrow(try decode(SudokuCell.self, good))
        XCTAssertThrowsError(try decode(SudokuCell.self, good.replacingOccurrences(of: "\"row\":3", with: "\"row\":9")))
        XCTAssertThrowsError(try decode(SudokuCell.self, good.replacingOccurrences(of: "\"col\":4", with: "\"col\":-1")))
        XCTAssertThrowsError(try decode(SudokuCell.self, good.replacingOccurrences(of: "\"value\":5", with: "\"value\":10")))
    }

    func testPuzzleWithABadGridFailsToDecode() throws {
        let puzzle = TestData.puzzle
        let good = try json(puzzle)
        XCTAssertNoThrow(try decode(SudokuPuzzle.self, good))
        XCTAssertThrowsError(try decode(SudokuPuzzle.self, good.replacingOccurrences(of: puzzle.initialGrid, with: String(puzzle.initialGrid.dropLast()))))
        XCTAssertThrowsError(try decode(SudokuPuzzle.self, good.replacingOccurrences(of: puzzle.solutionGrid, with: String(repeating: "x", count: 81))))
    }

    func testGameStateNeedsEightyOneDistinctCells() throws {
        var state = TestData.newGameState()
        XCTAssertNoThrow(try decode(GameState.self, try json(state)))
        state.cells.removeLast()
        XCTAssertThrowsError(try decode(GameState.self, try json(state)), "80 cells")
        state = TestData.newGameState()
        state.cells[1].col = 0 // two cells at position 0
        XCTAssertThrowsError(try decode(GameState.self, try json(state)), "a repeated position")
    }

    /// An import saved without the uniqueness flag, with a short grid, must not crash the launch count.
    @MainActor
    func testLaunchSetsAsideAnImportWithABadGrid() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = PersistenceManager(directory: directory)
        var state = TestData.newGameState()
        state.puzzle = SudokuPuzzle(id: "bad", difficulty: .easy, initialGrid: TestData.puzzle.initialGrid,
                                    solutionGrid: TestData.puzzle.solutionGrid, source: .imported)
        try manager.save([ImportedGame(gameState: state)], to: "imported_games.json")
        let url = directory.appendingPathComponent("imported_games.json")
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: TestData.puzzle.initialGrid, with: "123").write(to: url, atomically: true, encoding: .utf8)

        let controller = AppController(persistence: manager, timeProvider: MockTimeProvider(),
                                       imageStore: ImportedImageStore(directory: directory.appendingPathComponent("ImportedImages")))
        XCTAssertTrue(controller.importedGames.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("imported_games.corrupt-") }, "the damaged file is set aside")
    }

    /// A grid typed with dots is stored with zeros, so the next launch still loads it.
    @MainActor
    func testDottedImportGridSurvivesARelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = PersistenceManager(directory: directory)
        let store = ImportedImageStore(directory: directory.appendingPathComponent("ImportedImages"))
        let controller = AppController(persistence: manager, timeProvider: MockTimeProvider(), imageStore: store)
        let dotted = TestData.puzzle.initialGrid.replacingOccurrences(of: "0", with: ".")
        let made = await controller.createImportedGame(initialGrid: dotted)
        XCTAssertNotNil(made)
        let relaunched = AppController(persistence: manager, timeProvider: MockTimeProvider(), imageStore: store)
        XCTAssertEqual(relaunched.importedGames.count, 1)
    }

    /// A save from before the grid was normalised may hold dots; it must load, not be set aside.
    @MainActor
    func testLaunchLoadsAnImportWithADottedGrid() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = PersistenceManager(directory: directory)
        var state = TestData.newGameState()
        state.puzzle = SudokuPuzzle(id: "dots", difficulty: .easy, initialGrid: TestData.puzzle.initialGrid,
                                    solutionGrid: TestData.puzzle.solutionGrid, source: .imported)
        try manager.save([ImportedGame(gameState: state)], to: "imported_games.json")
        let url = directory.appendingPathComponent("imported_games.json")
        let dotted = TestData.puzzle.initialGrid.replacingOccurrences(of: "0", with: ".")
        let text = try String(contentsOf: url, encoding: .utf8)
        try text.replacingOccurrences(of: "\"initialGrid\":\"\(TestData.puzzle.initialGrid)\"", with: "\"initialGrid\":\"\(dotted)\"")
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains(dotted), "the fixture really holds dots")

        let controller = AppController(persistence: manager, timeProvider: MockTimeProvider(),
                                       imageStore: ImportedImageStore(directory: directory.appendingPathComponent("ImportedImages")))
        XCTAssertEqual(controller.importedGames.count, 1)
    }
}
