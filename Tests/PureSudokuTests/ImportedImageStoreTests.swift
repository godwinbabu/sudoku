import XCTest
import UIKit
@testable import PureSudoku

final class ImportedImageStoreTests: XCTestCase {
    func testCleanupKeepsMostRecentImages() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ImportedImageStore(directory: directory, maxImages: 2, maxDimension: 32, compressionQuality: 0.8)

        let image = makeImage(color: .red)
        _ = store.save(image: image)
        _ = store.save(image: image)
        _ = store.save(image: image)

        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        XCTAssertEqual(files.count, 2)
    }

    /// Over the limit, eviction skips photos an import still uses and deletes the oldest unused one.
    func testEvictionKeepsPhotosInUse() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = ImportedImageStore(directory: directory, maxImages: 2, maxDimension: 32, compressionQuality: 0.8)
        let image = makeImage(color: .red)
        let oldest = try XCTUnwrap(store.save(image: image))
        let unused = try XCTUnwrap(store.save(image: image, inUse: [oldest]))
        let newest = try XCTUnwrap(store.save(image: image, inUse: [oldest]))
        XCTAssertEqual(names(in: directory), [oldest, newest], "the unused photo goes, not the oldest")
        XCTAssertFalse(names(in: directory).contains(unused))

        let extra = try XCTUnwrap(store.save(image: image, inUse: [oldest, newest]))
        XCTAssertEqual(names(in: directory), [oldest, newest, extra], "all in use: nothing is deleted")
    }

    private func names(in directory: URL) -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return Set(files.map { $0.deletingPathExtension().lastPathComponent })
    }

    private func makeImage(color: UIColor) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10))
        return renderer.image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
    }
}

@MainActor
final class ImportImageLifecycleTests: XCTestCase {
    private func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }
    }

    private func imageExists(_ id: String, in dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("ImportedImages/\(id).jpg").path)
    }

    /// Two saves that overlap must each protect the other's photo from eviction.
    func testOverlappingSavesKeepEachOthersPhoto() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = ImportedImageStore(directory: dir.appendingPathComponent("ImportedImages", isDirectory: true), maxImages: 2)
        let controller = AppController(persistence: PersistenceManager(directory: dir), timeProvider: MockTimeProvider(), imageStore: store)
        let heldSaved = await controller.saveImportedImage(image())
        let held = try XCTUnwrap(heldSaved)
        let (imageA, imageB) = (image(), image())
        async let first = controller.saveImportedImage(imageA)
        async let second = controller.saveImportedImage(imageB)
        let (a, b) = await (first, second)
        let ids = try [XCTUnwrap(a), XCTUnwrap(b), held]
        for id in ids { XCTAssertTrue(imageExists(id, in: dir), "photo \(id) must survive") }
    }

    /// A cleanup that runs while a photo is saved (written, id not yet pending) must not delete it.
    func testCleanupDuringASaveKeepsThePhoto() async throws {
        let (controller, dir) = makeTestController()
        let firstSaved = await controller.saveImportedImage(image())
        let made = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: firstSaved)
        let game = try XCTUnwrap(made) // owns a photo, so deleting it changes the ids in use and runs the cleanup
        let photo = image()
        let save = Task { await controller.saveImportedImage(photo) }
        await Task.yield()
        controller.deleteImportedGame(id: game.id) // saves the list and runs the orphan cleanup
        let saved = await save.value
        let id = try XCTUnwrap(saved)
        XCTAssertTrue(imageExists(id, in: dir))
    }

    /// A cleanup skipped while a photo saves runs when the save ends, so a deleted import's photo goes.
    func testSkippedCleanupRunsAfterTheSave() async throws {
        let (controller, dir) = makeTestController()
        let firstSaved = await controller.saveImportedImage(image())
        let first = try XCTUnwrap(firstSaved)
        let made = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: first)
        let game = try XCTUnwrap(made)
        let photo = image()
        let save = Task { await controller.saveImportedImage(photo) }
        await Task.yield()
        controller.deleteImportedGame(id: game.id)
        let saved = await save.value
        XCTAssertNotNil(saved)
        XCTAssertFalse(imageExists(first, in: dir), "the deleted import's photo is cleaned up")
    }

    func testEveryImportKeepsItsImage() async throws {
        let (controller, dir) = makeTestController()
        let firstSaved = await controller.saveImportedImage(image())
        let first = try XCTUnwrap(firstSaved)
        let made = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: first)
        XCTAssertNotNil(made)
        let secondSaved = await controller.saveImportedImage(image())
        let second = try XCTUnwrap(secondSaved)
        XCTAssertTrue(imageExists(second, in: dir), "pending image must survive cleanup")
        let madeSecond = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: second)
        XCTAssertNotNil(madeSecond)
        XCTAssertTrue(imageExists(first, in: dir))
        XCTAssertTrue(imageExists(second, in: dir))
    }

    func testDeletingImportedGameRemovesItsImage() async throws {
        let (controller, dir) = makeTestController()
        let idSaved = await controller.saveImportedImage(image())
        let id = try XCTUnwrap(idSaved)
        let gameMade = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: id)
        let game = try XCTUnwrap(gameMade)
        XCTAssertEqual(controller.savedImports.map(\.id), [game.id])
        controller.deleteImportedGame(id: game.id)
        XCTAssertTrue(controller.savedImports.isEmpty)
        XCTAssertFalse(imageExists(id, in: dir))
    }

    func testDiscardedImportScreenDeletesItsImage() async throws {
        let (controller, dir) = makeTestController()
        let viewModel = ImportPuzzleViewModel(controller: controller)
        viewModel.updateImage(image())
        for _ in 0..<500 where viewModel.imageID == nil { try await Task.sleep(nanoseconds: 10_000_000) } // saved off the main thread
        let id = try XCTUnwrap(viewModel.imageID)
        XCTAssertTrue(imageExists(id, in: dir))
        viewModel.discardIfUnused()
        XCTAssertFalse(imageExists(id, in: dir))
    }

    func testDamagedImportListKeepsOldPhotos() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let imagesDir = dir.appendingPathComponent("ImportedImages", isDirectory: true)
        // A limit of 1, so the next photo is over it: eviction must not delete the old photo either.
        let store = ImportedImageStore(directory: imagesDir, maxImages: 1)
        let oldID = try XCTUnwrap(store.save(image: image()))
        try Data("not json".utf8).write(to: dir.appendingPathComponent("imported_games.json"))
        let controller = AppController(persistence: PersistenceManager(directory: dir), timeProvider: MockTimeProvider(), imageStore: store)
        let newIDSaved = await controller.saveImportedImage(image())
        let newID = try XCTUnwrap(newIDSaved)
        let made = await controller.createImportedGame(initialGrid: TestData.puzzle.initialGrid, imageID: newID)
        XCTAssertNotNil(made)
        XCTAssertTrue(imageExists(oldID, in: dir), "photo of the backed-up list must survive")
    }

    func testStalePhotoIsIgnoredAfterManualEdit() {
        let (controller, _) = makeTestController()
        let viewModel = ImportPuzzleViewModel(controller: controller)
        let token = viewModel.beginPhotoRequest()
        viewModel.selectedIndex = 0
        viewModel.setDigit(5)
        viewModel.applyPhoto(image(), token: token)
        XCTAssertNil(viewModel.image)
        XCTAssertEqual(viewModel.gridValues[0], 5)
    }
}

final class ImageOrientationTests: XCTestCase {
    func testSidewaysPhotoIsRedrawnUpright() throws {
        // A 40x20 bitmap flagged "rotate right", like an iPhone portrait photo.
        let raw = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        }
        let sideways = UIImage(cgImage: try XCTUnwrap(raw.cgImage), scale: raw.scale, orientation: .right)
        XCTAssertEqual(sideways.size, CGSize(width: 20, height: 40))

        let upright = SudokuImageDetector.upright(sideways)
        let cg = try XCTUnwrap(upright.cgImage)
        XCTAssertEqual(upright.imageOrientation, .up)
        XCTAssertLessThan(cg.width, cg.height, "pixels must now be portrait")
    }
}

final class ImageResizeTests: XCTestCase {
    func testResizeCapsPixelsNotPoints() throws {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let big = UIGraphicsImageRenderer(size: CGSize(width: 4032, height: 3024), format: format).image { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4032, height: 3024))
        }
        let store = ImportedImageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let resized = store.resize(image: big, maxDimension: 2048)
        let cg = try XCTUnwrap(resized.cgImage)
        XCTAssertEqual(cg.width, 2048)
        XCTAssertEqual(cg.height, 1536)
    }
}

final class ImportedImageBackupTests: XCTestCase {
    /// #64: import photos never go into iCloud or computer backups.
    func testTheImageFolderIsExcludedFromBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        _ = ImportedImageStore(directory: directory)
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}
