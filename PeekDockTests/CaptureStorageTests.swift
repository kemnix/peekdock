import XCTest
@testable import PeekDock

/// Every test uses a temporary session root, so nothing touches the real
/// `~/Library/Application Support/PeekDock/sessions`.
final class CaptureStorageTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = try TestImages.makeTempDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testSessionsRootIsUnderApplicationSupport() {
        let path = CaptureStorage.sessionsRoot.path
        XCTAssertTrue(path.hasSuffix("/PeekDock/sessions"), path)
        XCTAssertTrue(path.contains("Application Support"), path)
    }

    func testSaveWithoutSessionThrows() {
        let storage = CaptureStorage(root: tempDir)
        XCTAssertThrowsError(try storage.save(image: TestImages.make())) { error in
            guard case StorageError.noActiveSession = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(storage.slideCount, 0)
        XCTAssertNil(storage.sessionDirectory)
    }

    func testEndSessionWithoutSessionReturnsNil() {
        XCTAssertNil(CaptureStorage(root: tempDir).endSession())
    }

    func testSlideCountCountsOnlySlidePNGs() throws {
        let fm = FileManager.default
        for name in ["slide_0001.png", "slide_0002.PNG", "slide_0003.png", "other.png", "slide_0004.jpg", "notes.txt"] {
            XCTAssertTrue(fm.createFile(atPath: tempDir.appendingPathComponent(name).path, contents: Data([0])))
        }
        try fm.createDirectory(at: tempDir.appendingPathComponent("slide_dir"), withIntermediateDirectories: false)
        XCTAssertEqual(CaptureStorage.slideCount(in: tempDir), 3)
    }

    func testSlideCountOfMissingDirectoryIsZero() {
        XCTAssertEqual(CaptureStorage.slideCount(in: tempDir.appendingPathComponent("missing")), 0)
    }

    func testRemoveSessionDeletesDirectory() throws {
        let session = tempDir.appendingPathComponent("2026-01-01_00-00-00", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: false)
        try TestImages.writePNG(TestImages.make(), to: session.appendingPathComponent("slide_0001.png"))

        CaptureStorage.removeSession(at: session)

        XCTAssertFalse(FileManager.default.fileExists(atPath: session.path))
        // Removing again is harmless (logs an error, does not throw).
        CaptureStorage.removeSession(at: session)
    }

    // MARK: - Sessions in an injected root (#4)

    func testSessionNamesAreUniqueWithinTheSameSecond() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = CaptureStorage(root: tempDir)
        let second = CaptureStorage(root: tempDir)
        let third = CaptureStorage(root: tempDir)

        let a = try first.startSession(now: now)
        let b = try second.startSession(now: now)
        let c = try third.startSession(now: now)

        XCTAssertEqual(Set([a, b, c]).count, 3)
        XCTAssertEqual(b.lastPathComponent, a.lastPathComponent + "-2")
        XCTAssertEqual(c.lastPathComponent, a.lastPathComponent + "-3")
    }

    func testSaveNumbersSlidesAndEndSessionReportsCount() throws {
        let storage = CaptureStorage(root: tempDir)
        let dir = try storage.startSession()
        let u1 = try storage.save(image: TestImages.make())
        let u2 = try storage.save(image: TestImages.make())

        XCTAssertEqual(u1.lastPathComponent, "slide_0001.png")
        XCTAssertEqual(u2.lastPathComponent, "slide_0002.png")
        XCTAssertEqual(CaptureStorage.slideCount(in: dir), 2)

        let result = try XCTUnwrap(storage.endSession())
        XCTAssertEqual(result.directory, dir)
        XCTAssertEqual(result.slideCount, 2)
        XCTAssertNil(storage.sessionDirectory)
    }

    func testNewSessionDoesNotOverwritePreviousSlides() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let storage = CaptureStorage(root: tempDir)
        let first = try storage.startSession(now: now)
        _ = try storage.save(image: TestImages.make())
        _ = storage.endSession()
        let before = try Data(contentsOf: first.appendingPathComponent("slide_0001.png"))

        let second = try storage.startSession(now: now)
        _ = try storage.save(image: TestImages.make(size: CGSize(width: 64, height: 36)))

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("slide_0001.png")), before)
    }

    func testLeftoverSessionsAreNewestFirstAndDirectoriesOnly() throws {
        let fm = FileManager.default
        for name in ["2026-01-01_10-00-00", "2026-01-02_09-00-00", "2026-01-01_23-59-59"] {
            try fm.createDirectory(at: tempDir.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        XCTAssertTrue(fm.createFile(atPath: tempDir.appendingPathComponent("stray.txt").path, contents: Data()))

        let names = CaptureStorage.leftoverSessions(in: tempDir).map(\.lastPathComponent)
        XCTAssertEqual(names, ["2026-01-02_09-00-00", "2026-01-01_23-59-59", "2026-01-01_10-00-00"])
    }

    func testLeftoverSessionsOfMissingRootIsEmpty() {
        XCTAssertEqual(CaptureStorage.leftoverSessions(in: tempDir.appendingPathComponent("missing")), [])
    }
}
