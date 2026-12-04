import XCTest
@testable import PeekDock

/// `CaptureStorage.sessionsRoot` is hard-coded to `~/Library/Application Support/PeekDock/sessions`
/// and not injectable, so `startSession(now:)` (session-name collisions, #4), `save(image:)` with an active
/// session and `leftoverSessions()` are not exercised here: they would write into the real user directory.
/// Only the parts that work without touching it are covered.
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
        let storage = CaptureStorage()
        XCTAssertThrowsError(try storage.save(image: TestImages.make())) { error in
            guard case StorageError.noActiveSession = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(storage.slideCount, 0)
        XCTAssertNil(storage.sessionDirectory)
    }

    func testEndSessionWithoutSessionReturnsNil() {
        XCTAssertNil(CaptureStorage().endSession())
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
}
