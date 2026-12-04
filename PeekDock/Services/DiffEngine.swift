import CoreGraphics
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "DiffEngine")

/// Decides when a new, settled slide is on screen (#2, #13).
///
/// ## Usage
/// Feed the engine one *tick* at a time, in order (the capture pipeline ticks roughly every 0.5 s):
/// - `process(_:)` with the newest frame when the source produced new content, or
/// - `processUnchanged()` when the source reported no new content since the previous tick.
///
/// Each call returns `true` when the most recent frame (the last image passed to `process`) should be
/// saved as a new slide. `process(signature:)` is the same as `process(_:)` on a precomputed signature,
/// for tests. When capture stops, call `finalizePending()` once: it returns `true` if the most recent frame
/// has not been saved yet, is not caught mid-transition, and differs from the saved slides, so it should be
/// saved before the session ends. The engine is not thread-safe; confine it to one queue.
///
/// ## Algorithm
/// 1. Each frame is reduced to a small grayscale `Signature` (long side `analysisMaxDimension` px).
/// 2. The signature is divided into `blockSize`×`blockSize` blocks. A block *changed* between two signatures
///    when at least `blockChangeFraction` of its pixels differ by more than `pixelDelta`. Deciding per block
///    (instead of a whole-frame mean) catches small changes such as one new bullet line, while isolated
///    specks (a cursor) stay below the per-block threshold. Each block keeps a 16-tick change history.
/// 3. **Fully stable** (the normal path): when *no* block changed for `requiredStableTicks` ticks, the frame
///    is judged on every block, with no live mask: it is saved iff it differs from the last saved slide and
///    is not a duplicate of a recently saved one. Content that was moving a moment ago (a burst of quick
///    flips, a fade) therefore cannot hide the slide that finally landed.
/// 4. **Dynamic mask** (video tiles, GIFs): a block that changed in ≥ `dynamicChangeCount` of the last
///    `dynamicWindowTicks` ticks is *moving*. A moving set of at most `smallDynamicFraction` of all blocks is
///    masked right away (a GIF or a video tile). A larger moving set looks exactly like a burst of quick slide
///    flips over the text area, so only its blocks that also changed in ≥ `sustainedChangeCount` of the last
///    16 ticks (≈ 6 s, a playing video) are masked. Nothing is masked when fewer than `minStaticFraction` of
///    the blocks would remain (a full-screen video or a transition).
/// 5. **Partially stable**: when the unmasked blocks have not changed for `requiredStableTicks +
///    maskedExtraStableTicks` ticks, the frame is judged on the unmasked blocks only. This verdict can only
///    *save* (the unmasked part differs from the last saved slide and from recent slides). "Same" or
///    "duplicate" judged with a mask is provisional: nothing is committed and the frame is judged again on
///    later ticks, finally by the fully-stable rule once the motion stops. The extra ticks let a short build
///    animation finish before a masked save would capture it half-way.
/// 6. Video pauses: when the frame is fully stable but differs from the last saved slide only inside a small
///    region that was moving recently (≥ `recentChangeCount` of the last 16 ticks), the verdict is
///    provisional too, so a tile that freezes for a second does not re-save the slide.
/// 7. If `duplicateLookback > 0`, a candidate that matches the last saved slide or one of the
///    `duplicateLookback` slides saved before it (going back to a previous slide) is not saved again; the
///    baseline just moves to it.
///
/// A saved slide remembers the blocks that were masked when it was saved (their content was arbitrary video)
/// if they form a small region (≤ `smallDynamicFraction`), and comparisons against that slide ignore those
/// blocks, so a tile that stops on a different frame does not re-save the slide. A large mask is not
/// remembered: it may have been a long flip burst, and remembering it could hide every later slide. A size change (window resize) compares by resampling the saved slide to the new size.
final class DiffEngine {
    struct Signature {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        func hasSameSize(as other: Signature) -> Bool {
            width == other.width && height == other.height
        }
    }

    // MARK: Tunables (need on-device tuning)

    /// Long side of the analysis image in pixels.
    var analysisMaxDimension = 256
    /// Block edge length in analysis pixels.
    var blockSize = 16
    /// Per-pixel gray-level difference (0–255) that counts as "changed".
    var pixelDelta = 32
    /// Fraction (0–1) of a block's pixels that must change for the block to count as changed. Lower = more sensitive.
    var blockChangeFraction = 0.08
    /// Consecutive ticks without any change before a frame is settled (2 ticks ≈ 1 s at 2 fps). 1–14.
    var requiredStableTicks = 2
    /// Additional quiet ticks the unmasked blocks need before a frame is judged with a dynamic mask.
    var maskedExtraStableTicks = 2
    /// A block that changed in at least `dynamicChangeCount` of the last `dynamicWindowTicks` ticks is moving.
    var dynamicChangeCount = 3
    var dynamicWindowTicks = 4
    /// A moving set covering at most this share (0–1) of all blocks is masked as soon as it is detected.
    var smallDynamicFraction = 0.10
    /// In a larger moving set, only blocks that changed in at least this many of the last 16 ticks are masked.
    var sustainedChangeCount = 12
    /// Masked evaluation needs at least this share (0–1) of all blocks left unmasked.
    var minStaticFraction = 0.30
    /// A block that changed in at least this many of the last 16 ticks counts as recently moving (step 6).
    var recentChangeCount = 3
    /// `finalizePending()` skips the frame when the last tick changed more than this share (0–1) of all blocks
    /// or any block outside the dynamic mask.
    var finalizeMaxChangeFraction = 0.25
    /// How many slides saved before the last one are also checked for duplicates. 0 disables duplicate skipping.
    var duplicateLookback = 3

    // MARK: State

    private struct SavedSlide {
        let signature: Signature
        /// Blocks that were masked as dynamic when the slide was saved; ignored when comparing against it.
        let ignoredBlocks: [Bool]
    }

    private var previous: Signature?
    private var baseline: SavedSlide?
    private var recentSaved: [SavedSlide] = []
    /// Ticks since the current frame size was first seen (saturating).
    private var ticksSinceReset = 0
    /// One bit per tick (LSB = most recent): did the block change?
    private var blockHistory: [UInt16] = []

    func reset() {
        previous = nil
        baseline = nil
        recentSaved = []
        ticksSinceReset = 0
        blockHistory = []
    }

    /// Feeds a new frame. Returns true if this frame should be saved as a new slide.
    func process(_ image: CGImage) -> Bool {
        guard let signature = makeSignature(of: image) else { return false }
        return process(signature: signature)
    }

    /// Feeds a precomputed signature. Returns true if it should be saved as a new slide.
    func process(signature: Signature) -> Bool {
        if let prev = previous, prev.hasSameSize(as: signature) {
            pushHistory(changedBlocks(prev, signature))
        } else {
            // First frame or size changed (window resized): start over for stabilization.
            blockHistory = Array(repeating: 0, count: blockCount(width: signature.width, height: signature.height))
            ticksSinceReset = 0
        }
        previous = signature
        return evaluate()
    }

    /// Feeds a tick in which nothing changed. Returns true if the last frame should be saved as a new slide.
    func processUnchanged() -> Bool {
        guard previous != nil else { return false }
        pushHistory(nil)
        return evaluate()
    }

    /// Call once when capture stops, before discarding the latest frame. Returns true if the most recent frame
    /// should be saved now even though it may not have settled. It is skipped when it is still in motion: the
    /// last tick changed a block outside the dynamic mask (the frame arrived on that tick, e.g. a mid-fade
    /// frame) or more than `finalizeMaxChangeFraction` of all blocks (a full-screen video after sharing ended).
    /// Otherwise it is saved iff it differs from the last saved slide and is not a duplicate of a recently
    /// saved one, ignoring only the blocks that are moving now or were recently in a small region (step 6); the
    /// saved slides' recorded masks are not applied, so a change hidden by an old mask is not lost. On true the frame is recorded as saved, so a
    /// second call returns false.
    func finalizePending() -> Bool {
        guard let current = previous, ticksSinceReset >= 1 else { return false }
        var mask = dynamicMask()
        // Also ignore a small region that was moving recently (a video tile that is paused, or resumed just now).
        if let recent = recentlyMovingSmallRegion() {
            mask = zip(mask, recent).map { $0 || $1 }
        }
        var lastChanged = 0
        for (index, history) in blockHistory.enumerated() where history & 1 != 0 {
            if !mask[index] { return false }
            lastChanged += 1
        }
        if Double(lastChanged) > Double(blockHistory.count) * finalizeMaxChangeFraction { return false }

        if let baseline, !differs(baseline, current, mask: mask, applyRecordedMask: false) { return false }
        if duplicateLookback > 0, recentSaved.suffix(duplicateLookback + 1).contains(where: {
            !differs($0, current, mask: mask, applyRecordedMask: false)
        }) {
            return false
        }
        commitSave(current, mask: mask)
        logger.info("Saving the last, not yet settled frame at end of capture")
        return true
    }

    func makeSignature(of image: CGImage) -> Signature? {
        let longSide = max(image.width, image.height)
        guard longSide > 0 else { return nil }
        let scale = min(1.0, Double(analysisMaxDimension) / Double(longSide))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))

        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            // Downscale + grayscale conversion in one pass; area averaging also suppresses compression noise.
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? Signature(width: width, height: height, pixels: pixels) : nil
    }

    // MARK: - Private

    private func evaluate() -> Bool {
        guard let current = previous else { return false }
        if isQuiet(ticks: requiredStableTicks, outside: nil) {
            return evaluateFullyStable(current)
        }
        let mask = dynamicMask()
        guard mask.contains(true),
              isQuiet(ticks: requiredStableTicks + max(0, maskedExtraStableTicks), outside: mask) else { return false }
        return evaluateMasked(current, mask: mask)
    }

    /// Step 3 (and 6): nothing changed for `requiredStableTicks`; judge every block.
    private func evaluateFullyStable(_ current: Signature) -> Bool {
        // A small region that was moving recently (a paused video tile) only defers the verdict.
        let recent = recentlyMovingSmallRegion()

        if let baseline, !differs(baseline, current, mask: []) { return false }
        if duplicateLookback > 0 {
            let earlier = recentSaved.suffix(duplicateLookback + 1)
            if let match = earlier.last(where: { !differs($0, current, mask: []) }) {
                baseline = match
                logger.info("Settled on a previously saved slide; skipping duplicate")
                return false
            }
        }
        if let recent {
            if let baseline, !differs(baseline, current, mask: recent) {
                logger.debug("Differs only where content was moving recently; deferring")
                return false
            }
            if duplicateLookback > 0,
               recentSaved.suffix(duplicateLookback + 1).contains(where: { !differs($0, current, mask: recent) }) {
                return false
            }
        }
        commitSave(current, mask: [])
        logger.info("New settled slide detected")
        return true
    }

    /// Step 5: the unmasked blocks have settled while masked blocks keep moving. Can only save; "same" and
    /// "duplicate" are provisional and commit nothing.
    private func evaluateMasked(_ current: Signature, mask: [Bool]) -> Bool {
        if let baseline, !differs(baseline, current, mask: mask) { return false }
        if duplicateLookback > 0,
           recentSaved.suffix(duplicateLookback + 1).contains(where: { !differs($0, current, mask: mask) }) {
            logger.debug("Possible duplicate while blocks are masked; deferring")
            return false
        }
        commitSave(current, mask: mask)
        logger.info("New slide detected around moving content")
        return true
    }

    private func commitSave(_ signature: Signature, mask: [Bool]) {
        // Only a small mask (a tile, a GIF) is remembered. A large one may have been a long burst of flips over
        // the text area rather than video; remembering it would hide every later slide that differs only there.
        let masked = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        let isSmall = Double(masked) <= Double(mask.count) * smallDynamicFraction
        let slide = SavedSlide(signature: signature, ignoredBlocks: isSmall ? mask : [])
        baseline = slide
        recentSaved.append(slide)
        if recentSaved.count > duplicateLookback + 1 {
            recentSaved.removeFirst(recentSaved.count - (duplicateLookback + 1))
        }
    }

    /// True if any block differs between the saved slide and `current`, ignoring blocks in `mask` (the live
    /// dynamic mask, or empty) and, if `applyRecordedMask`, the blocks the saved slide recorded as video.
    /// A saved slide of another size is resampled to `current`'s size and compared with a ±1 px registration
    /// tolerance (resampling shifts edges slightly); its recorded mask no longer lines up and is not applied.
    private func differs(_ saved: SavedSlide, _ current: Signature, mask: [Bool],
                         applyRecordedMask: Bool = true) -> Bool {
        let changed: [Bool]
        var ignored = mask
        if saved.signature.hasSameSize(as: current) {
            changed = changedBlocks(saved.signature, current)
            if applyRecordedMask, saved.ignoredBlocks.count == changed.count {
                ignored = ignored.count == changed.count
                    ? zip(ignored, saved.ignoredBlocks).map { $0 || $1 }
                    : saved.ignoredBlocks
            }
        } else {
            let resampled = resample(saved.signature, width: current.width, height: current.height)
            changed = changedBlocks(resampled, current, tolerance: 1)
        }
        guard ignored.count == changed.count else { return changed.contains(true) }
        return zip(changed, ignored).contains { $0 && !$1 }
    }

    private func blockCount(width: Int, height: Int) -> Int {
        let size = max(1, blockSize)
        return ((width + size - 1) / size) * ((height + size - 1) / size)
    }

    /// Per-block "changed" flags (row-major) for two signatures of the same size. With `tolerance > 0`, a pixel
    /// of `b` only counts as changed if it differs from every pixel of `a` within `tolerance` px.
    private func changedBlocks(_ a: Signature, _ b: Signature, tolerance: Int = 0) -> [Bool] {
        let size = max(1, blockSize)
        let width = a.width, height = a.height
        let blocksX = (width + size - 1) / size
        let blocksY = (height + size - 1) / size
        var changedCounts = [Int](repeating: 0, count: blocksX * blocksY)
        let delta = pixelDelta
        let radius = max(0, tolerance)

        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for y in 0..<height {
                    let rowBase = (y / size) * blocksX
                    let offset = y * width
                    for x in 0..<width {
                        let value = Int(pb[offset + x])
                        var d = abs(Int(pa[offset + x]) - value)
                        if d > delta, radius > 0 {
                            search: for ny in max(0, y - radius)...min(height - 1, y + radius) {
                                for nx in max(0, x - radius)...min(width - 1, x + radius) {
                                    d = min(d, abs(Int(pa[ny * width + nx]) - value))
                                    if d <= delta { break search }
                                }
                            }
                        }
                        if d > delta {
                            changedCounts[rowBase + x / size] += 1
                        }
                    }
                }
            }
        }

        var result = [Bool](repeating: false, count: changedCounts.count)
        for by in 0..<blocksY {
            let blockHeight = min(size, height - by * size)
            for bx in 0..<blocksX {
                let blockWidth = min(size, width - bx * size)
                let index = by * blocksX + bx
                let needed = max(1, Int((Double(blockWidth * blockHeight) * blockChangeFraction).rounded(.up)))
                result[index] = changedCounts[index] >= needed
            }
        }
        return result
    }

    /// Bilinear resample of `s` to `width`×`height` (pixel centers aligned).
    private func resample(_ s: Signature, width: Int, height: Int) -> Signature {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let sx = Double(s.width) / Double(width)
        let sy = Double(s.height) / Double(height)
        for y in 0..<height {
            let fy = min(max(0, (Double(y) + 0.5) * sy - 0.5), Double(s.height - 1))
            let y0 = Int(fy), y1 = min(y0 + 1, s.height - 1)
            let wy = fy - Double(y0)
            for x in 0..<width {
                let fx = min(max(0, (Double(x) + 0.5) * sx - 0.5), Double(s.width - 1))
                let x0 = Int(fx), x1 = min(x0 + 1, s.width - 1)
                let wx = fx - Double(x0)
                let top = Double(s.pixels[y0 * s.width + x0]) * (1 - wx) + Double(s.pixels[y0 * s.width + x1]) * wx
                let bottom = Double(s.pixels[y1 * s.width + x0]) * (1 - wx) + Double(s.pixels[y1 * s.width + x1]) * wx
                pixels[y * width + x] = UInt8(min(255, max(0, (top * (1 - wy) + bottom * wy).rounded())))
            }
        }
        return Signature(width: width, height: height, pixels: pixels)
    }

    private func pushHistory(_ changed: [Bool]?) {
        for i in blockHistory.indices {
            let bit: UInt16 = (changed.map { i < $0.count && $0[i] } ?? false) ? 1 : 0
            blockHistory[i] = (blockHistory[i] << 1) | bit
        }
        ticksSinceReset = min(ticksSinceReset + 1, 1 << 20)
    }

    /// True if at least `ticks` ticks were seen at this frame size and no block (outside `mask`, if given)
    /// changed during the last `ticks` ticks.
    private func isQuiet(ticks: Int, outside mask: [Bool]?) -> Bool {
        let n = min(max(1, ticks), 16)
        guard ticksSinceReset >= n else { return false }
        let recentBits = UInt16(truncatingIfNeeded: (1 << n) - 1)
        for (index, history) in blockHistory.enumerated() where history & recentBits != 0 {
            if let mask, index < mask.count, mask[index] { continue }
            return false
        }
        return true
    }

    /// Blocks to ignore as dynamic (see the type documentation, step 4); all false when nothing qualifies.
    private func dynamicMask() -> [Bool] {
        let total = blockHistory.count
        let none = [Bool](repeating: false, count: total)
        let window = min(max(1, dynamicWindowTicks), 16)
        let windowBits = UInt16(truncatingIfNeeded: (1 << window) - 1)
        var mask = blockHistory.map { ($0 & windowBits).nonzeroBitCount >= dynamicChangeCount }
        var count = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard count > 0 else { return none }
        if Double(count) > Double(total) * smallDynamicFraction {
            // Too large to trust right away: could be quick flips. Keep only content that kept moving for long.
            for i in mask.indices where mask[i] && blockHistory[i].nonzeroBitCount < sustainedChangeCount {
                mask[i] = false
                count -= 1
            }
            guard count > 0 else { return none }
        }
        if Double(total - count) < Double(total) * minStaticFraction { return none }
        return mask
    }

    /// Step 6: blocks that changed in ≥ `recentChangeCount` of the last 16 ticks, if they form a small region.
    private func recentlyMovingSmallRegion() -> [Bool]? {
        let mask = blockHistory.map { $0.nonzeroBitCount >= recentChangeCount }
        let count = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard count > 0, Double(count) <= Double(mask.count) * smallDynamicFraction else { return nil }
        return mask
    }
}
