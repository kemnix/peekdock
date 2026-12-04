import CoreGraphics
import Foundation
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "Pipeline")

/// Turns captured frames into saved slides for one capture session (#6).
///
/// `DiffEngine` and `CaptureStorage` are touched only on `queue`, a serial queue that is also the SCStream
/// sample handler queue, so frames are processed in order and never concurrently.
///
/// Ticks: every complete frame is one tick. When ScreenCaptureKit sends no new content (static window: it
/// delivers only `.idle` frames, which carry no image), a timer on the same queue feeds
/// `DiffEngine.processUnchanged()` every `idleTickInterval`, so a slide that settled and stays still is
/// still recognized as stable.
final class CapturePipeline: @unchecked Sendable {
    let queue = DispatchQueue(label: "dev.kemnix.peekdock.capture-pipeline", qos: .userInitiated)

    /// Slightly longer than the 0.5 s stream frame interval, so jitter in frame delivery is not mistaken for idleness.
    var idleTickInterval: TimeInterval = 0.6

    // Confined to `queue`.
    private let diffEngine = DiffEngine()
    private let storage = CaptureStorage()
    private var latestFrame: CGImage?
    private var idleTimer: DispatchSourceTimer?
    private var isRunning = false

    /// Called on `queue` after a slide was written, with the session's slide count and the saved image.
    private let onSlideSaved: @Sendable (Int, CGImage) -> Void

    init(onSlideSaved: @escaping @Sendable (Int, CGImage) -> Void) {
        self.onSlideSaved = onSlideSaved
    }

    /// Creates the session directory and starts accepting frames.
    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let dir = try self.storage.startSession()
                    self.diffEngine.reset()
                    self.latestFrame = nil
                    self.isRunning = true
                    self.scheduleIdleTimer()
                    continuation.resume(returning: dir)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Must be called on `queue` (it is the stream's sample handler queue).
    func handleFrame(_ image: CGImage) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard isRunning else { return }
        latestFrame = image
        if diffEngine.process(image) {
            saveLatestFrame()
        }
        scheduleIdleTimer()
    }

    /// Stops accepting frames, waits for work already queued (pending saves) and ends the session.
    /// If the latest frame has not settled yet but differs from the last saved slide, it is saved first, so
    /// a slide shown just before stopping is not lost; a frame caught mid-transition (a fade frame, live
    /// full-window video) is not (see `DiffEngine.finalizePending()`). Call after the stream has stopped. Returns nil if the
    /// session never started.
    func finish() async -> CaptureSessionResult? {
        await withCheckedContinuation { continuation in
            queue.async {
                let wasRunning = self.isRunning
                self.isRunning = false
                self.idleTimer?.cancel()
                self.idleTimer = nil
                if wasRunning, self.diffEngine.finalizePending() {
                    self.saveLatestFrame()
                }
                self.latestFrame = nil
                continuation.resume(returning: self.storage.endSession())
            }
        }
    }

    // MARK: - Private (on queue)

    private func scheduleIdleTimer() {
        if idleTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.setEventHandler { [weak self] in self?.idleTick() }
            timer.schedule(deadline: .now() + idleTickInterval, repeating: idleTickInterval)
            timer.resume()
            idleTimer = timer
        } else {
            idleTimer?.schedule(deadline: .now() + idleTickInterval, repeating: idleTickInterval)
        }
    }

    private func idleTick() {
        guard isRunning else { return }
        if diffEngine.processUnchanged() {
            saveLatestFrame()
        }
    }

    private func saveLatestFrame() {
        guard let frame = latestFrame else { return }
        do {
            _ = try storage.save(image: frame)
            onSlideSaved(storage.slideCount, frame)
        } catch {
            // Don't use localizedDescription here: it localizes via the main actor.
            logger.error("Failed to save slide: \(String(describing: error))")
        }
    }
}
