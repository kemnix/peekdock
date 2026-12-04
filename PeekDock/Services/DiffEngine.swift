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
/// for tests. The engine is not thread-safe; confine it to one queue.
///
/// ## Algorithm
/// 1. Each frame is reduced to a small grayscale `Signature` (long side `analysisMaxDimension` px).
/// 2. The signature is divided into `blockSize`×`blockSize` blocks. A block *changed* between two signatures
///    when at least `blockChangeFraction` of its pixels differ by more than `pixelDelta`. Deciding per block
///    (instead of a whole-frame mean) catches small changes such as one new bullet line, while isolated
///    specks (a cursor) stay below the per-block threshold.
/// 3. Blocks that keep changing (in ≥ `dynamicChangeCount` of the last 8 ticks: a video tile, an animation) are
///    *dynamic* and ignored by both tests below, so they neither block stabilization nor cause repeat saves.
/// 4. A tick is *stable* when no static block changed since the previous tick. Once the frame has been stable
///    for `requiredStableTicks` ticks in a row, it is compared with the baseline (the last saved slide); if any
///    static block differs, it is a new slide. Transitional frames (fades) are therefore never saved, and there
///    is no cooldown that could swallow a quick second slide.
/// 5. If `duplicateLookback > 0`, a new slide that matches the last saved slide or one of the `duplicateLookback`
///    slides saved before it (going back to a previous slide) is not saved again; the baseline just moves to it.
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
    /// A block that changed in at least this many of the last 8 ticks is treated as dynamic and ignored.
    /// High enough that quick slide flipping (incl. fade frames) is not mistaken for motion.
    var dynamicChangeCount = 5
    /// How many slides saved before the last one are also checked for duplicates. 0 disables duplicate skipping.
    var duplicateLookback = 3

    // MARK: State

    private var previous: Signature?
    private var baseline: Signature?
    private var recentSaved: [Signature] = []
    private var stableTicks = 0
    /// One bit per tick (LSB = most recent): did the block change?
    private var blockHistory: [UInt8] = []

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

        if let baseline, !differs(baseline, current) {
            return false
        }

        // Going back to a recently saved slide: move the baseline but don't save a duplicate.
        if duplicateLookback > 0 {
            let earlier = recentSaved.suffix(duplicateLookback + 1)
            if earlier.contains(where: { !differs($0, current) }) {
                baseline = current
                logger.info("Settled on a previously saved slide; skipping duplicate")
                return false
            }
        }

        baseline = current
        recentSaved.append(current)
        if recentSaved.count > duplicateLookback + 1 {
            recentSaved.removeFirst(recentSaved.count - (duplicateLookback + 1))
        }
        logger.info("New settled slide detected")
        return true
    }

    /// True if any static (non-dynamic) block differs. Different sizes always differ.
    private func differs(_ a: Signature, _ b: Signature) -> Bool {
        guard a.hasSameSize(as: b) else { return true }
        let mask = dynamicMask()
        guard mask.count == blockCount(width: a.width, height: a.height) else {
            return changedBlocks(a, b).contains(true)
        }
        return zip(changedBlocks(a, b), mask).contains { $0 && !$1 }
    }

    private func blockCount(width: Int, height: Int) -> Int {
        let size = max(1, blockSize)
        return ((width + size - 1) / size) * ((height + size - 1) / size)
    }

    /// Per-block "changed" flags (row-major) for two signatures of the same size.
    private func changedBlocks(_ a: Signature, _ b: Signature) -> [Bool] {
        let size = max(1, blockSize)
        let width = a.width, height = a.height
        let blocksX = (width + size - 1) / size
        let blocksY = (height + size - 1) / size
        var changedCounts = [Int](repeating: 0, count: blocksX * blocksY)
        let delta = pixelDelta

        a.pixels.withUnsafeBufferPointer { pa in
            b.pixels.withUnsafeBufferPointer { pb in
                for y in 0..<height {
                    let rowBase = (y / size) * blocksX
                    let offset = y * width
                    for x in 0..<width {
                        let d = Int(pa[offset + x]) - Int(pb[offset + x])
                        if d > delta || d < -delta {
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

    private func pushHistory(_ changed: [Bool]?) {
        for i in blockHistory.indices {
            let bit: UInt8 = (changed.map { i < $0.count && $0[i] } ?? false) ? 1 : 0
            blockHistory[i] = (blockHistory[i] << 1) | bit
        }
    }

    private func dynamicMask() -> [Bool] {
        blockHistory.map { $0.nonzeroBitCount >= dynamicChangeCount }
    }
}
