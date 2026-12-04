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
        // New size: first frame only resets, then it must settle again. The same rectangles on a 4:3 canvas
        // land elsewhere relative to the frame, so after resampling this is a different slide.
        XCTAssertEqual(savedIndices(settle(resized)), [2])
    }

    // MARK: - Review findings (PR #18)

    // Signature-level fixtures from the reviewer's simulation: 256 × 144 signature = 16 × 9 blocks of 16 px.
    // The body (text) area is 8 × 4 = 32 blocks (22 %), the picture 5 × 6 = 30 blocks.
    private typealias Fill = (x0: Int, y0: Int, x1: Int, y1: Int, v: UInt8)

    private func sig(_ fills: [Fill], height: Int = 144) -> DiffEngine.Signature {
        var p = [UInt8](repeating: 255, count: 256 * height)
        for f in fills { for y in f.y0..<f.y1 { for x in f.x0..<f.x1 { p[y * 256 + x] = f.v } } }
        return DiffEngine.Signature(width: 256, height: height, pixels: p)
    }

    private func body(_ k: Int) -> [Fill] {
        let levels: [UInt8] = [0, 100, 200, 50, 150, 10, 120, 220]
        return [(x0: 0, y0: 32, x1: 128, y1: 96, v: levels[k])]
    }

    private let sigTitle: [Fill] = [(x0: 0, y0: 0, x1: 200, y1: 16, v: 0)]
    private let sigPicture: [Fill] = [(x0: 160, y0: 32, x1: 240, y1: 128, v: 0)]
    private func sigTile(_ v: UInt8) -> [Fill] { [(x0: 208, y0: 112, x1: 256, y1: 144, v: v)] }

    /// Like `savedIndices`, for signatures (`nil` = unchanged tick).
    private func savedIndices(signatures: [DiffEngine.Signature?]) -> [Int] {
        signatures.enumerated().compactMap { index, signature in
            let saved = signature.map { engine.process(signature: $0) } ?? engine.processUnchanged()
            return saved ? index : nil
        }
    }

    /// Finding 1: after a burst of quick flips the settled slide F must be saved, even though it differs from
    /// the earlier saved slide A only in the area the flips kept changing.
    func testSettledSlideAfterQuickFlipsIsSaved() {
        let a = sig(sigTitle + body(0))
        let b = sig(sigTitle + body(1) + sigPicture)
        let f = sig(sigTitle + body(7))
        var ticks: [DiffEngine.Signature?] = [a, nil, nil, nil, b, nil, nil, nil]
        ticks += (2...6).map { sig(sigTitle + body($0) + sigPicture) }   // ticks 8–12, one tick each
        ticks += [f] + Array(repeating: nil, count: 30)                  // F at 13
        // A (2), B (6), F once it has settled (15). Before the fix F was judged a duplicate of A: never saved.
        XCTAssertEqual(savedIndices(signatures: ticks), [2, 6, 15])
    }

    /// Finding 1, long burst: flipping long enough for the text area to count as dynamic must only delay the
    /// verdict on F (a masked "duplicate" is provisional), never drop it.
    func testSlideHiddenByDynamicMaskIsSavedOnceMaskClears() {
        let a = sig(sigTitle + body(0))
        let b = sig(sigTitle + body(1) + sigPicture)
        let f = sig(sigTitle + body(7))
        var ticks: [DiffEngine.Signature?] = [a, nil, nil, nil, b, nil, nil, nil]
        ticks += (0..<12).map { sig(sigTitle + body($0.isMultiple(of: 2) ? 2 : 3) + sigPicture) }  // 8–19
        ticks += [f] + Array(repeating: nil, count: 20)                                            // F at 20
        let saved = savedIndices(signatures: ticks)
        XCTAssertEqual(saved.prefix(2), [2, 6])
        XCTAssertEqual(saved.count, 3, "Expected A, B and F, got \(saved)")
        XCTAssertGreaterThan(saved.last ?? 0, 20, "F must be saved after it appears, got \(saved)")
    }

    /// Finding 2: a slide visible for a single tick during fast flipping must not be saved as settled.
    func testOneTickSlidesDuringFastFlippingAreNotSaved() {
        let b = sig(sigTitle + body(1) + sigPicture)
        var ticks: [DiffEngine.Signature?] = [b, nil, nil, nil]
        ticks += (2...7).map { sig(sigTitle + body($0)) }              // 6 one-tick flips at 4–9
        ticks += [sig(sigTitle + body(0))] + Array(repeating: nil, count: 12)  // lands at 10
        // B (2) and the landing slide (12) only. Before the fix flip #6 was saved at tick 9.
        XCTAssertEqual(savedIndices(signatures: ticks), [2, 12])
    }

    /// Finding 2 with full-size frames: flipping through slides whose text covers most of the frame, ending in
    /// a mid-fade frame, saves neither the one-tick slides nor the fade frame.
    func testFastFlippingOverLargeAreaThenFadeSavesOnlySettledSlides() {
        func textSlide(_ k: Int) -> CGImage {
            TestImages.bars((0..<8).map { line in
                CGRect(x: 20 + (k * 37 + line * 53) % 120, y: 20 + line * 32, width: 300 + (k * 29) % 150, height: 14)
            })
        }
        var ticks = settle(slideA) + settle(slideB)                          // saved at 2, 5
        ticks += (0..<6).map { .frame(textSlide($0)) }                       // 6–11
        ticks += [.frame(TestImages.blend(textSlide(5), slideC, fraction: 0.5))]  // 12
        ticks += settle(slideC, extra: 10)                                   // C at 13, saved at 15
        XCTAssertEqual(savedIndices(ticks), [2, 5, 15])
    }

    /// A small animated tile is still ignored (no blocking, no repeats), and when it stops on a different frame
    /// the slide is not saved again: the saved slide remembers the tile's blocks as video.
    func testTileThatStopsOnDifferentFrameIsNotSavedAgain() {
        var ticks: [DiffEngine.Signature?] = (0..<20).map {
            sig(sigTitle + body(0) + sigTile($0.isMultiple(of: 2) ? 0 : 150))
        }
        ticks += [sig(sigTitle + body(0) + sigTile(80))] + Array(repeating: nil, count: 20)
        XCTAssertEqual(savedIndices(signatures: ticks).count, 1)
        // finalizePending() compares every block (no mask at all), so the stopped tile counts as a difference:
        // one near-duplicate at stop is the accepted cost of never losing the last slide.
        XCTAssertTrue(engine.finalizePending())
        XCTAssertFalse(engine.finalizePending())
    }

    func testRevisitWhileTileAnimatesIsNotSavedAgain() {
        func withTile(_ base: [Fill]) -> [DiffEngine.Signature?] {
            (0..<20).map { sig(base + sigTile($0.isMultiple(of: 2) ? 0 : 150)) }
        }
        let ticks = withTile(sigTitle + body(0)) + withTile(sigTitle + body(1) + sigPicture) + withTile(sigTitle + body(0))
        let saved = savedIndices(signatures: ticks)
        XCTAssertEqual(saved.count, 2, "Expected A and B only, got \(saved)")
        XCTAssertTrue(saved.allSatisfy { $0 < 40 }, "Revisit of A must not be saved, got \(saved)")
    }

    /// Finding 3: the reviewer's crop case — same content, signature height 144 → 136.
    func testCropAspectChangeOfSameSlideIsNotSavedAgain() {
        let ticks: [DiffEngine.Signature?] = [sig(sigTitle), nil, nil, nil, sig(sigTitle, height: 136), nil, nil, nil, nil]
        XCTAssertEqual(savedIndices(signatures: ticks), [2])
    }

    /// Finding 3: the same slide rendered into a slightly different aspect (window resize) is not a new slide,
    /// but the smallest real change (one added bullet) during the resize still is.
    func testResizedSameSlideIsNotSavedButChangeDuringResizeIs() {
        let newSize = CGSize(width: 512, height: 272)
        func stretched(_ image: CGImage) -> CGImage {
            TestImages.make(size: newSize) { ctx in ctx.draw(image, in: CGRect(origin: .zero, size: newSize)) }
        }
        XCTAssertEqual(engine.makeSignature(of: stretched(slideA))?.height, 136)
        XCTAssertEqual(savedIndices(settle(slideA)), [2])
        XCTAssertEqual(savedIndices(settle(stretched(slideA), extra: 5)), [])
        XCTAssertEqual(savedIndices(settle(stretched(slideAWithExtraBullet))), [2])
        // And back at the original size: both versions were saved already.
        XCTAssertEqual(savedIndices(settle(slideAWithExtraBullet, extra: 3)), [])
    }

    // MARK: - finalizePending() (finding 4)

    func testFinalizeWithoutFramesDoesNothing() {
        XCTAssertFalse(engine.finalizePending())
    }

    func testFinalizeSavesUnsettledLastSlideOnce() {
        XCTAssertEqual(savedIndices(settle(slideA) + [.frame(slideB), .unchanged]), [2])
        // Capture stops before B settled: B must still be saved, exactly once.
        XCTAssertTrue(engine.finalizePending())
        XCTAssertFalse(engine.finalizePending())
    }

    func testFinalizeSkipsAlreadySavedSlide() {
        XCTAssertEqual(savedIndices(settle(slideA, extra: 3)), [2])
        XCTAssertFalse(engine.finalizePending())
    }

    func testFinalizeSkipsUnsettledRevisitOfSavedSlide() {
        XCTAssertEqual(savedIndices(settle(slideA) + settle(slideB) + [.frame(slideA)]), [2, 5])
        XCTAssertFalse(engine.finalizePending())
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
