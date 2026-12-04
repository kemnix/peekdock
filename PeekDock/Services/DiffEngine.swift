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
/// has not been saved yet and differs from the saved slides, so it should be saved before the session ends.
/// The engine is not thread-safe; confine it to one queue.
///
/// ## Algorithm
/// 1. Each frame is reduced to a small grayscale `Signature` (long side `analysisMaxDimension` px).
/// 2. The signature is divided into `blockSize`×`blockSize` blocks. A block *changed* between two signatures
///    when at least `blockChangeFraction` of its pixels differ by more than `pixelDelta`. Deciding per block
///    (instead of a whole-frame mean) catches small changes such as one new bullet line, while isolated
///    specks (a cursor) stay below the per-block threshold.
/// 3. *Dynamic* blocks: a block that changed in ≥ `dynamicChangeCount` of the last 16 ticks (a video tile, an
///    animation). The dynamic set is only trusted (the *mask*) when it covers at most `maxDynamicFraction` of
///    all blocks; a larger set is a transition (a burst of slide flips, a fade), not motion, and masks nothing.
///    Requiring the change to be sustained over most of 16 ticks (≈ 5 s) keeps a short burst of quick flips
///    confined to one region (e.g. the text area) from being mistaken for a video tile.
/// 4. A tick is *stable* when no unmasked block changed since the previous tick. Once the frame has been
///    stable for `requiredStableTicks` ticks in a row, it is compared with the baseline (the last saved slide);
///    if any unmasked block differs, it is a candidate new slide. Transitional frames (fades) are therefore
///    never saved, and there is no cooldown that could swallow a quick second slide.
/// 5. If `duplicateLookback > 0`, a candidate that matches the last saved slide or one of the
///    `duplicateLookback` slides saved before it (going back to a previous slide) is not saved again; the
///    baseline just moves to it.
///
/// Verdicts that rely on the mask are provisional: "no difference" or "duplicate" judged while blocks are
/// masked never moves the baseline; the frame is simply re-evaluated on the next tick, and once the mask has
/// cleared it is judged on all blocks. Only a match on every block commits a duplicate. A saved slide
/// remembers the blocks that were masked when it was saved (their content was arbitrary video), and
/// comparisons against that slide ignore those blocks, so a tile that stops on a different frame does not
/// re-save the slide. A size change (window resize) compares by resampling the saved slide to the new size.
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
    /// Consecutive stable ticks required before a frame is considered settled (2 ticks ≈ 1 s at 2 fps).
    var requiredStableTicks = 2
    /// A block that changed in at least this many of the last 16 ticks (1–16) is treated as dynamic.
    /// High enough that a burst of quick slide flips (incl. fade frames) is not mistaken for motion:
    /// at 2 ticks/s a region must keep changing for ≈ 5 s.
    var dynamicChangeCount = 10
    /// Largest share (0–1) of all blocks that may be masked as dynamic. A larger dynamic set is treated as a
    /// transition: nothing is masked, so every change resets stability.
    var maxDynamicFraction = 0.25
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
    private var stableTicks = 0
    /// One bit per tick (LSB = most recent): did the block change?
    private var blockHistory: [UInt16] = []

    func reset() {
        previous = nil
        baseline = nil
        recentSaved = []
        stableTicks = 0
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
            let changed = changedBlocks(prev, signature)
            pushHistory(changed)
            let staticChange = zip(changed, dynamicMask()).contains { $0 && !$1 }
            stableTicks = staticChange ? 0 : stableTicks + 1
        } else {
            // First frame or size changed (window resized): start over for stabilization.
            blockHistory = Array(repeating: 0, count: blockCount(width: signature.width, height: signature.height))
            stableTicks = 0
        }
        previous = signature
        return evaluate()
    }

    /// Feeds a tick in which nothing changed. Returns true if the last frame should be saved as a new slide.
    func processUnchanged() -> Bool {
        guard previous != nil else { return false }
        pushHistory(nil)
        stableTicks += 1
        return evaluate()
    }

    /// Call once when capture stops, before discarding the latest frame. Returns true if the most recent frame
    /// should be saved now even though it may not have settled: it differs, comparing every block (no dynamic
    /// or recorded video mask is applied), from the last saved slide and is not an exact duplicate of a
    /// recently saved one. On true the frame is recorded as saved, so a second call returns false.
    /// Trade-off: with a constantly animating tile the last frame always differs somewhere, so stopping adds one
    /// near-duplicate of the current slide; that is preferred over risking the loss of the last slide.
    func finalizePending() -> Bool {
        guard let current = previous else { return false }
        if let baseline, !differs(baseline, current, mask: [], applyRecordedMask: false) { return false }
        if duplicateLookback > 0, recentSaved.suffix(duplicateLookback + 1).contains(where: {
            !differs($0, current, mask: [], applyRecordedMask: false)
        }) {
            return false
        }
        commitSave(current, mask: [])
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
        guard let current = previous, stableTicks >= requiredStableTicks else { return false }
        let mask = dynamicMask()
        let isMasking = mask.contains(true)

        // Not (visibly) different from the last saved slide. While masking, this is provisional: nothing is
        // committed, and the frame is judged again on every tick until the mask clears.
        if let baseline, !differs(baseline, current, mask: mask) {
            return false
        }

        // Going back to a recently saved slide: move the baseline but don't save a duplicate.
        if duplicateLookback > 0 {
            let earlier = recentSaved.suffix(duplicateLookback + 1)
            if let match = earlier.last(where: { !differs($0, current, mask: []) }) {
                // Every block matches (apart from what that slide itself recorded as video): a real duplicate.
                baseline = match
                logger.info("Settled on a previously saved slide; skipping duplicate")
                return false
            }
            if isMasking, earlier.contains(where: { !differs($0, current, mask: mask) }) {
                // Matches only outside the masked blocks: don't commit either way, re-check once the mask clears.
                logger.debug("Possible duplicate while blocks are masked; deferring")
                return false
            }
        }

        commitSave(current, mask: mask)
        logger.info("New settled slide detected")
        return true
    }

    private func commitSave(_ signature: Signature, mask: [Bool]) {
        let slide = SavedSlide(signature: signature, ignoredBlocks: mask)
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
    }

    /// Blocks to ignore as dynamic (see the type documentation, step 3). Empty-equivalent (all false) when the
    /// dynamic set is too large to be a video tile.
    private func dynamicMask() -> [Bool] {
        let mask = blockHistory.map { $0.nonzeroBitCount >= dynamicChangeCount }
        let dynamicCount = mask.reduce(0) { $0 + ($1 ? 1 : 0) }
        if dynamicCount > 0, Double(dynamicCount) > Double(mask.count) * maxDynamicFraction {
            return Array(repeating: false, count: mask.count)
        }
        return mask
    }
}
