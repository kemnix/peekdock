import XCTest
import CoreGraphics
@testable import PeekDock

final class WindowPresenceTests: XCTestCase {
    func testPresentWhenListed() {
        XCTAssertEqual(CaptureSession.windowPresence(of: 42, in: [1, 42, 7]), .present)
    }

    func testGoneWhenListFetchedWithoutIt() {
        XCTAssertEqual(CaptureSession.windowPresence(of: 42, in: [1, 7]), .gone)
    }

    func testUnknownWhenListUnavailable() {
        // A failed fetch must never end the capture.
        XCTAssertEqual(CaptureSession.windowPresence(of: 42, in: nil), .unknown)
    }

    func testUnknownWhenListEmpty() {
        XCTAssertEqual(CaptureSession.windowPresence(of: 42, in: []), .unknown)
    }
}

final class QuitBlockerTests: XCTestCase {
    func testNothingRunning() {
        XCTAssertNil(QuitBlocker.current(isCapturing: false, isFinishingCapture: false, isExporting: false))
    }

    func testEachState() {
        XCTAssertEqual(QuitBlocker.current(isCapturing: true, isFinishingCapture: false, isExporting: false), .capturing)
        XCTAssertEqual(QuitBlocker.current(isCapturing: false, isFinishingCapture: true, isExporting: false), .finishingCapture)
        XCTAssertEqual(QuitBlocker.current(isCapturing: false, isFinishingCapture: false, isExporting: true), .exporting)
    }

    func testPriority() {
        XCTAssertEqual(QuitBlocker.current(isCapturing: true, isFinishingCapture: true, isExporting: true), .capturing)
        XCTAssertEqual(QuitBlocker.current(isCapturing: false, isFinishingCapture: true, isExporting: true), .finishingCapture)
    }
}

final class LocalizationFormatTests: XCTestCase {
    private static let languages = ["en", "ja"]

    private func bundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        return try XCTUnwrap(Bundle(path: path))
    }

    /// Keys formatted with a Swift `Int` must use a 64-bit specifier; `%d` would truncate.
    func testIntegerKeysUse64BitSpecifier() throws {
        let keys = ["notch.slidesCount", "menu.capturingCount", "time.secondsAgo", "time.minutesAgo", "review.selectedCount"]
        let big = 5_000_000_000
        for language in Self.languages {
            let bundle = try bundle(language)
            for key in keys {
                let format = bundle.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertNotEqual(format, key, "\(language) \(key) missing")
                let text = String(format: format, locale: Locale(identifier: language), arguments: [big])
                XCTAssertTrue(text.contains("5000000000") || text.contains("5,000,000,000"), "\(language) \(key): \(text)")
            }
        }
    }

    func testRecoveryBodyFormats() throws {
        for language in Self.languages {
            let format = try bundle(language).localizedString(forKey: "recovery.body", value: nil, table: nil)
            let text = String(format: format, locale: Locale(identifier: language), arguments: [5_000_000_000, "DATE"])
            XCTAssertTrue((text.contains("5000000000") || text.contains("5,000,000,000")) && text.contains("DATE"), "\(language): \(text)")
        }
    }

    func testNewKeysAreTranslated() throws {
        let keys = [
            "status.stoppedWindowClosed", "status.reviewFailed",
            "quit.capturing.title", "quit.capturing.body", "quit.capturing.confirm",
            "quit.finishing.title", "quit.finishing.body", "quit.finishing.confirm",
            "quit.exporting.title", "quit.exporting.body", "quit.exporting.confirm",
        ]
        for language in Self.languages {
            let bundle = try bundle(language)
            for key in keys {
                XCTAssertNotEqual(bundle.localizedString(forKey: key, value: nil, table: nil), key, "\(language) \(key)")
            }
        }
    }

    func testOnboardingStorageMentionsApplicationSupport() throws {
        for language in Self.languages {
            let bundle = try bundle(language)
            for key in ["onboarding.terms.howItWorks.storage", "onboarding.tutorial.step3.body"] {
                let text = bundle.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertTrue(text.contains("~/Library/Application Support/PeekDock/"), "\(language) \(key)")
                XCTAssertFalse(text.contains("~/Documents"), "\(language) \(key)")
            }
        }
    }
}
