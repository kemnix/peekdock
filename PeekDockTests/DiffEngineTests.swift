import CoreGraphics
import XCTest
@testable import PeekDock

final class DiffEngineTests: XCTestCase {
    private enum Tick {
        case frame(CGImage)
        case unchanged
    }

    // MARK: Fixtures (CG coordinates, origin bottom-left, 512 × 288)

    private static let title = CGRect(x: 40, y: 230, width: 300, height: 24)
    private static let bullets = [
        CGRect(x: 60, y: 180, width: 250, height: 12),
        CGRect(x: 60, y: 150, width: 220, height: 12),
        CGRect(x: 60, y: 120, width: 260, height: 12),
    ]
    private static let extraBullet = CGRect(x: 60, y: 90, width: 240, height: 12)

    private let slideA = TestImages.bars([title] + bullets)
    private let slideAWithExtraBullet = TestImages.bars([title] + bullets + [extraBullet])
    private let slideB = TestImages.bars([
        CGRect(x: 40, y: 230, width: 400, height: 24),
        CGRect(x: 280, y: 40, width: 190, height: 150),
        CGRect(x: 40, y: 150, width: 180, height: 12),
    ])
    private let slideC = TestImages.bars(
        [CGRect(x: 100, y: 120, width: 312, height: 48)],
        color: CGColor(gray: 1, alpha: 1),
        background: CGColor(gray: 0.15, alpha: 1)
    )

    private var engine: DiffEngine!

    override func setUp() {
        super.setUp()
        engine = DiffEngine()
    }

    /// Feeds `ticks` in order and returns the indices of the ticks that reported a new slide.
    private func savedIndices(_ ticks: [Tick]) -> [Int] {
        ticks.enumerated().compactMap { index, tick in
            let saved: Bool
            switch tick {
            case .frame(let image): saved = engine.process(image)
            case .unchanged: saved = engine.processUnchanged()
            }
            return saved ? index : nil
        }
    }

    /// A frame followed by enough unchanged ticks to settle.
    private func settle(_ image: CGImage, extra: Int = 0) -> [Tick] {
        [.frame(image)] + Array(repeating: .unchanged, count: engine.requiredStableTicks + extra)
    }

    // MARK: - Basics

    func testSignatureIsDownscaledToAnalysisSize() throws {
        let signature = try XCTUnwrap(engine.makeSignature(of: slideA))
        XCTAssertEqual(signature.width, 256)
        XCTAssertEqual(signature.height, 144)
        XCTAssertEqual(signature.pixels.count, 256 * 144)
    }

    func testUnchangedBeforeAnyFrameDoesNothing() {
        XCTAssertFalse(engine.processUnchanged())
        XCTAssertFalse(engine.processUnchanged())
    }

    func testFirstSlideSavedOnlyAfterStabilizing() {
        // Frame, then requiredStableTicks (2) quiet ticks: saved on the 2nd quiet tick, not before.
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
    }

    func testRepeatedIdenticalFramesCountAsStable() {
        XCTAssertEqual(savedIndices([.frame(slideA), .frame(slideA), .frame(slideA)]), [2])
    }

    func testNoSaveWhileUnchanged() {
        XCTAssertEqual(savedIndices(settle(slideA, extra: 10)), [2])
        XCTAssertEqual(savedIndices([.frame(slideA), .frame(slideA), .unchanged, .unchanged]), [])
    }

    func testNewSlideIsSaved() {
        XCTAssertEqual(savedIndices(settle(slideA, extra: 2)), [2])
        XCTAssertEqual(savedIndices(settle(slideB, extra: 2)), [2])
    }

    func testFastSlideChangeSavesBoth() {
        // B appears immediately after A settled (no cooldown should swallow it).
        let ticks = settle(slideA) + settle(slideB)
        XCTAssertEqual(savedIndices(ticks), [2, 5])
    }

    func testRapidFlippingThroughSeveralSlidesSavesEach() {
        let ticks = settle(slideA) + settle(slideB) + settle(slideC)
        XCTAssertEqual(savedIndices(ticks), [2, 5, 8])
    }

    func testSlideShownShorterThanStabilizationIsNotSaved() {
        // B is visible for a single tick only (index 3), then C settles (frame at 4, saved at 6).
        let ticks = settle(slideA) + [.frame(slideB)] + settle(slideC)
        XCTAssertEqual(savedIndices(ticks), [2, 6])
    }

    func testMidFadeFrameIsNotSavedOnlyFinalFrame() {
        XCTAssertEqual(savedIndices(settle(slideA)), [2])

        let fade: [Tick] = [
            .frame(TestImages.blend(slideA, slideB, fraction: 0.33)),
            .frame(TestImages.blend(slideA, slideB, fraction: 0.66)),
        ]
        // Fade frames at 0–1, B at 2: saved exactly once, when B has settled (index 4).
        XCTAssertEqual(savedIndices(fade + settle(slideB, extra: 3)), [4])
        // The baseline is B (not a blended frame): B again is not a new slide.
        XCTAssertEqual(savedIndices(settle(slideB, extra: 3)), [])
    }

    func testSingleFadeFrameThenFinalFrame() {
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
        let ticks: [Tick] = [.frame(TestImages.blend(slideA, slideB, fraction: 0.5))] + settle(slideB)
        XCTAssertEqual(savedIndices(ticks), [3])
    }

    func testSmallChangeOneAddedBulletIsDetected() {
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
        XCTAssertEqual(savedIndices(settle(slideAWithExtraBullet)), [2])
    }

    func testIsolatedSpeckIsIgnored() {
        // A 2×2 px mark (a cursor tip) is below the per-block threshold.
        let withSpeck = TestImages.make { ctx in
            ctx.draw(self.slideA, in: CGRect(origin: .zero, size: TestImages.defaultSize))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 450, y: 40, width: 2, height: 2))
        }
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
        XCTAssertEqual(savedIndices(settle(withSpeck, extra: 2)), [])
    }

    func testRevisitOfPreviousSlideIsNotSavedAgain() {
        XCTAssertGreaterThanOrEqual(engine.duplicateLookback, 1)
        let ticks = settle(slideA) + settle(slideB) + settle(slideA) + settle(slideC)
        // A (2), B (5), back to A (8: skipped), C (11).
        XCTAssertEqual(savedIndices(ticks), [2, 5, 11])
    }

    func testRevisitIsSavedWhenDuplicateLookbackDisabled() {
        engine.duplicateLookback = 0
        let ticks = settle(slideA) + settle(slideB) + settle(slideA)
        XCTAssertEqual(savedIndices(ticks), [2, 5, 8])
    }

    func testAnimatedRegionDoesNotBlockOrRepeatSaves() {
        // A "video tile" in the corner changes every tick while the slide itself stays the same.
        func frame(_ tick: Int) -> CGImage {
            TestImages.make { ctx in
                ctx.draw(self.slideA, in: CGRect(origin: .zero, size: TestImages.defaultSize))
                ctx.setFillColor(CGColor(gray: tick.isMultiple(of: 2) ? 0 : 0.6, alpha: 1))
                ctx.fill(CGRect(x: 416, y: 0, width: 96, height: 64))
            }
        }
        let saved = savedIndices((0..<20).map { .frame(frame($0)) })
        XCTAssertEqual(saved.count, 1, "Expected exactly one save once the tile is recognized as dynamic, got \(saved)")
    }

    func testFrameSizeChangeRestartsStabilization() {
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
        let resized = TestImages.bars([Self.title] + Self.bullets, size: CGSize(width: 640, height: 480))
        // New size: first frame only resets, then it must settle again; a different size is a new slide.
        XCTAssertEqual(savedIndices(settle(resized)), [2])
    }

    // MARK: - reset()

    func testResetForgetsPreviousFrameAndSavedSlides() {
        XCTAssertEqual(savedIndices(settle(slideA) + settle(slideB)), [2, 5])

        engine.reset()

        // No previous frame: unchanged ticks do nothing.
        XCTAssertFalse(engine.processUnchanged())
        XCTAssertFalse(engine.processUnchanged())
        XCTAssertFalse(engine.processUnchanged())
        // Saved-slide history is cleared: B and A count as new again.
        XCTAssertEqual(savedIndices(settle(slideB) + settle(slideA)), [2, 5])
    }

    func testResetMidStabilizationRequiresFullStabilizationAgain() {
        XCTAssertEqual(savedIndices([.frame(slideA), .unchanged]), [])
        engine.reset()
        XCTAssertEqual(savedIndices([.unchanged]), [])
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
    }
}
