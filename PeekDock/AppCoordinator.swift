import Foundation
import CoreGraphics
import AppKit
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "Coordinator")

@MainActor
@Observable
final class AppCoordinator {
    /// Why a capture ended. Every way a capture can end goes through `stopCapture(reason:)` (#5).
    enum StopReason {
        case user
        case zoomQuit
        /// The captured window no longer exists (e.g. the user left the meeting).
        case windowClosed
        case streamError(any Error)
        case startFailed(any Error)
        case appTerminating
    }

    let appState = AppState()

    private let zoomMonitor: ZoomMonitor
    private let captureManager: ScreenCaptureManager
    private let regionSelector = RegionSelectorWindowController()
    private let reviewWindow = ReviewWindowController()

    /// The running capture, if any. Cleared as soon as a stop begins.
    private var session: CaptureSession?
    /// Incremented for every new capture; callbacks carrying an older value are ignored (#6).
    private var generation = 0
    /// The stop currently in progress (stream stop → pending saves → end session → review).
    private var stopTask: Task<Void, Never>?
    /// Leftover sessions from earlier runs that are still to be offered for review.
    private var pendingRecovery: [URL] = []
    /// The export currently running (writes files, then removes the session directory).
    private var exportTask: Task<Void, Error>?
    /// True while the quit confirmation is on screen; reviews and recovery prompts wait for the answer.
    private var isConfirmingQuit = false
    /// A finished session whose review was held back while the quit confirmation was showing.
    private var deferredReview: URL?
    /// Set once the app has committed to quitting; no review window or recovery prompt opens after that.
    private(set) var isTerminating = false

    init() {
        let state = appState
        self.zoomMonitor = ZoomMonitor(appState: state)
        self.captureManager = ScreenCaptureManager(appState: state)
        zoomMonitor.onZoomTerminated = { [weak self] in
            self?.handleZoomTerminated()
        }
    }

    func start() {
        captureManager.checkPermission()
        zoomMonitor.start()
    }

    /// What, if anything, should make quitting ask first.
    var quitBlocker: QuitBlocker? {
        QuitBlocker.current(isCapturing: session != nil, isFinishingCapture: stopTask != nil, isExporting: exportTask != nil)
    }

    func toggleCapture() {
        if session != nil {
            Task { await stopCapture(reason: .user) }
        } else {
            beginRegionSelection()
        }
    }

    // MARK: - Region Selection

    private func beginRegionSelection() {
        guard !appState.isSelectingRegion, stopTask == nil else { return }
        guard !reviewWindow.isOpen else {
            // #3: one session at a time; finish the open review first.
            appState.notice = .reviewOpen
            return
        }
        guard appState.isZoomRunning else {
            appState.notice = .zoomNotRunning
            return
        }
        guard appState.hasScreenCapturePermission else {
            appState.notice = .permissionRequired
            return
        }

        appState.notice = nil
        appState.isSelectingRegion = true

        Task {
            do {
                let snapshot = try await captureManager.takeZoomSnapshot()
                guard appState.isSelectingRegion else { return } // cancelled meanwhile (Zoom quit)
                presentRegionSelector(snapshot: snapshot)
            } catch {
                logger.error("Failed to take snapshot: \(error.localizedDescription)")
                appState.isSelectingRegion = false
                appState.notice = .snapshotFailed(error)
            }
        }
    }

    private func presentRegionSelector(snapshot: NSImage) {
        regionSelector.show(
            snapshot: snapshot,
            onConfirm: { [weak self] region in
                Task { @MainActor in self?.onRegionSelected(region) }
            },
            onCancel: { [weak self] in
                Task { @MainActor in self?.onRegionCancelled() }
            }
        )
    }

    private func onRegionSelected(_ region: CGRect) {
        guard appState.isSelectingRegion else { return }
        appState.isSelectingRegion = false
        startCapture(cropRegion: region)
    }

    private func onRegionCancelled() {
        appState.isSelectingRegion = false
        appState.notice = nil
    }

    // MARK: - Capture

    private func startCapture(cropRegion: CGRect?) {
        guard session == nil, stopTask == nil, !reviewWindow.isOpen else { return }

        generation += 1
        let token = generation

        let newSession: CaptureSession
        do {
            newSession = try captureManager.makeSession(
                cropRegion: cropRegion,
                onSlideSaved: { [weak self] count, image in
                    // Called on the pipeline queue; hop to main in order.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.slideSaved(count: count, image: image, token: token)
                        }
                    }
                },
                onStreamStopped: { [weak self] error in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.streamStopped(with: error, token: token)
                        }
                    }
                },
                onWindowClosed: { [weak self] in
                    self?.windowClosed(token: token)
                }
            )
        } catch {
            appState.notice = .captureFailed(error)
            return
        }

        session = newSession
        appState.notice = nil
        appState.captureCount = 0
        appState.lastCaptureTime = nil
        appState.lastCapturedImage = nil
        appState.isCapturing = true

        Task {
            do {
                _ = try await newSession.start()
            } catch is CancellationError {
                // Stopped while starting; the stop path already handles cleanup.
            } catch {
                logger.error("Failed to start capture: \(error.localizedDescription)")
                guard token == generation else { return }
                await stopCapture(reason: .startFailed(error))
            }
        }
    }

    /// The single stop path: stop the stream → write pending saves → end the session →
    /// show the review (or delete the empty session). Safe to call repeatedly and from any trigger.
    func stopCapture(reason: StopReason) async {
        if let stopTask {
            await stopTask.value
            return
        }
        guard let session else { return }

        self.session = nil
        generation += 1 // invalidate callbacks from the stopped session
        appState.isCapturing = false
        appState.isFinishingCapture = true

        let task = Task {
            let result = await session.stop()
            finishStop(result: result, reason: reason)
        }
        stopTask = task
        await task.value
        stopTask = nil
    }

    private func finishStop(result: CaptureSessionResult?, reason: StopReason) {
        appState.isFinishingCapture = false
        let slideCount = result?.slideCount ?? 0

        switch reason {
        case .user: appState.notice = slideCount == 0 ? .noSlidesCaptured : nil
        case .zoomQuit: appState.notice = .stoppedZoomQuit
        case .windowClosed: appState.notice = .stoppedWindowClosed
        case .streamError(let error): appState.notice = .streamStopped(error)
        case .startFailed(let error): appState.notice = .captureFailed(error)
        case .appTerminating: appState.notice = nil
        }

        guard let result, result.slideCount > 0 else { return } // empty session directory is already removed

        if case .appTerminating = reason {
            // Kept on disk; offered for review on next launch.
            return
        }
        if isTerminating {
            // A stop that was already finishing when the user chose to quit: don't open the review just
            // before the app goes away. The session stays on disk and is offered on next launch.
            logger.info("Quitting; keeping \(result.directory.path) for next launch")
            return
        }
        if isConfirmingQuit {
            // Shown if the user cancels the quit.
            deferredReview = result.directory
            return
        }
        guard !reviewWindow.isOpen else {
            // Never replace an open review; this session will be offered on next launch.
            logger.info("Review already open; keeping \(result.directory.path) for later")
            return
        }
        showReview(sessionDirectory: result.directory)
    }

    private func slideSaved(count: Int, image: CGImage, token: Int) {
        guard token == generation, session != nil else { return }
        appState.captureCount = count
        appState.lastCaptureTime = Date()
        appState.lastCapturedImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func streamStopped(with error: any Error, token: Int) {
        guard token == generation, session != nil else { return }
        Task { await stopCapture(reason: .streamError(error)) }
    }

    /// The poll in `CaptureSession` found the captured window gone. Same stop path as every other trigger;
    /// if ScreenCaptureKit also reports the stream stopped, the generation check / `stopCapture` dedupe it.
    private func windowClosed(token: Int) {
        guard token == generation, session != nil else { return }
        Task { await stopCapture(reason: .windowClosed) }
    }

    private func handleZoomTerminated() {
        if appState.isSelectingRegion {
            regionSelector.close()
            appState.isSelectingRegion = false
        }
        if session != nil {
            Task { await stopCapture(reason: .zoomQuit) }
        }
    }

    // MARK: - Review

    private func showReview(sessionDirectory: URL) {
        let opened = reviewWindow.show(
            sessionDirectory: sessionDirectory,
            onExport: { [weak self] options in
                try await self?.export(options: options, sessionDirectory: sessionDirectory)
            },
            onDiscard: { [weak self] in
                CaptureStorage.removeSession(at: sessionDirectory)
                self?.appState.notice = nil
                self?.reviewDidFinish()
            }
        )
        guard !opened else { return }
        // The session stays on disk and is offered again on next launch; move on to the next leftover.
        appState.notice = .reviewFailed
        reviewDidFinish()
    }

    private func export(options: ReviewExportOptions, sessionDirectory: URL) async throws {
        // The whole export, including removing the session afterwards, is one task so that quitting can
        // wait for it to finish (#9) instead of leaving a half-written folder behind.
        let task = Task { @MainActor [weak self] in
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try PdfExporter.export(slides: options.slides, format: options.format, destination: options.destination)
                }.value
            } catch {
                logger.error("Export failed: \(error.localizedDescription)")
                self?.appState.notice = .exportFailed(error)
                throw error
            }
            self?.appState.notice = .exportCompleted
            CaptureStorage.removeSession(at: sessionDirectory)
            self?.reviewDidFinish()
        }
        exportTask = task
        defer { exportTask = nil }
        try await task.value
    }

    // MARK: - Quitting

    /// Call before showing the quit confirmation; a stop that finishes meanwhile holds back its review.
    func beginQuitConfirmation() {
        isConfirmingQuit = true
    }

    /// The user cancelled the quit: show whatever was held back while the confirmation was up.
    func cancelQuit() {
        isConfirmingQuit = false
        if let dir = deferredReview {
            deferredReview = nil
            if !reviewWindow.isOpen {
                showReview(sessionDirectory: dir)
                return
            }
        }
        // Deferred: never run the recovery alert inside applicationShouldTerminate.
        reviewDidFinish()
    }

    /// The user confirmed quitting: stop a running capture (or wait for a stop in progress) and wait for a
    /// running export. Nothing opens a review afterwards; finished sessions are offered on next launch.
    func prepareForTermination() async {
        isConfirmingQuit = false
        isTerminating = true
        deferredReview = nil
        pendingRecovery = []
        await stopCapture(reason: .appTerminating)
        if let exportTask {
            _ = await exportTask.result // failure or success; either way the quit goes ahead
        }
    }

    /// After a review is closed, continue offering leftover sessions (if any remain from launch).
    private func reviewDidFinish() {
        guard !pendingRecovery.isEmpty, !isTerminating else { return }
        Task {
            // Let the review window finish closing first.
            try? await Task.sleep(for: .milliseconds(300))
            offerNextLeftoverSession()
        }
    }

    // MARK: - Leftover sessions (#5)

    /// Looks for sessions left behind by an earlier run (quit or crash during capture or review),
    /// deletes empty ones and offers to review or delete the rest, newest first.
    func offerLeftoverSessions() {
        guard session == nil, stopTask == nil else { return }
        pendingRecovery = CaptureStorage.leftoverSessions().filter { dir in
            if CaptureStorage.slideCount(in: dir) == 0 {
                CaptureStorage.removeSession(at: dir)
                return false
            }
            return true
        }
        offerNextLeftoverSession()
    }

    private func offerNextLeftoverSession() {
        guard session == nil, stopTask == nil, !reviewWindow.isOpen, !isTerminating, !isConfirmingQuit else { return }
        guard !pendingRecovery.isEmpty else { return }
        let dir = pendingRecovery.removeFirst()
        let count = CaptureStorage.slideCount(in: dir)
        guard count > 0 else {
            if FileManager.default.fileExists(atPath: dir.path) { CaptureStorage.removeSession(at: dir) }
            offerNextLeftoverSession()
            return
        }

        let l10n = LocalizationManager.shared
        let created = (try? dir.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        let dateText = created.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(l10n.locale))

        let alert = NSAlert()
        alert.messageText = l10n.t("recovery.title")
        alert.informativeText = l10n.t("recovery.body", count, dateText)
        alert.alertStyle = .informational
        alert.addButton(withTitle: l10n.t("recovery.review"))
        let deleteButton = alert.addButton(withTitle: l10n.t("recovery.delete"))
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: l10n.t("recovery.later"))

        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            showReview(sessionDirectory: dir)
        case .alertSecondButtonReturn:
            CaptureStorage.removeSession(at: dir)
            offerNextLeftoverSession()
        default:
            pendingRecovery = []
        }
    }
}

/// Why quitting should ask for confirmation first, in priority order.
enum QuitBlocker: Equatable {
    /// A capture is running; it is stopped before quitting.
    case capturing
    /// A stop is writing its last slides; quitting waits for it.
    case finishingCapture
    /// An export is writing files; quitting waits for it.
    case exporting

    static func current(isCapturing: Bool, isFinishingCapture: Bool, isExporting: Bool) -> QuitBlocker? {
        if isCapturing { return .capturing }
        if isFinishingCapture { return .finishingCapture }
        if isExporting { return .exporting }
        return nil
    }
}
