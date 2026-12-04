import AppKit
import SwiftUI
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "ReviewWindow")

@MainActor
final class ReviewWindowController {
    private var window: ReviewPanel?
    private var session: ReviewSession?
    private var onDiscard: (() -> Void)?

    /// Contract (shared between capture and review work):
    /// - `onExport` performs the export off the main thread. It throws on failure; the window stays open
    ///   so the user can retry. On success the window closes.
    /// - `onDiscard` is called after the user confirms discarding the session.
    /// - `sessionDirectory` is owned by this review; callers must not reuse AppState for cleanup.
    /// - `show` returns false if the review could not be opened (slides unreadable, no screen, another review
    ///   open). The session directory is left untouched; the caller reports it.
    var isOpen: Bool { window != nil }

    @discardableResult
    func show(sessionDirectory: URL,
              onExport: @escaping (ReviewExportOptions) async throws -> Void,
              onDiscard: @escaping () -> Void) -> Bool {
        guard window == nil else {
            // Only one review at a time; the caller is expected to check `isOpen`.
            // The new session's files stay in the temp directory untouched.
            logger.error("Review window already open; ignoring session \(sessionDirectory.path)")
            window?.makeKeyAndOrderFront(nil)
            return false
        }

        let session = ReviewSession()
        do {
            try session.loadSlides(from: sessionDirectory)
        } catch {
            logger.error("Failed to load slides: \(error.localizedDescription)")
            return false
        }
        guard !session.slides.isEmpty else {
            logger.error("No slides in \(sessionDirectory.path)")
            return false
        }
        guard let screen = NSScreen.preferredForNewWindow else {
            logger.error("No screen to show the review on")
            return false
        }

        let reviewView = ReviewView(
            session: session,
            onSave: { [weak self] options in
                self?.performExport(options, using: onExport)
            },
            onCancel: { [weak self] in
                self?.attemptCancel()
            }
        )
        let hostingView = NSHostingView(rootView: reviewView.environment(LocalizationManager.shared))

        let visible = screen.visibleFrame
        let windowWidth: CGFloat = min(1000, visible.width)
        let windowHeight: CGFloat = min(700, visible.height)
        let windowRect = NSRect(
            x: visible.midX - windowWidth / 2,
            y: visible.midY - windowHeight / 2,
            width: windowWidth,
            height: windowHeight
        )

        let window = ReviewPanel(
            contentRect: windowRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.bindLocalizedTitle("review.window.title")
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.level = .floating
        window.isMovableByWindowBackground = false
        window.hidesOnDeactivate = false
        window.contentView = hostingView
        window.backgroundColor = .black

        // Fallback for keys the focused SwiftUI view did not consume (e.g. when the list is not
        // first responder). Routed to the session object directly, never to a copied view struct.
        window.keyHandler = { [weak session] event in
            guard let session, !session.isExporting else { return false }
            switch event.specialKey {
            case .upArrow?, .leftArrow?:
                session.selectPrevious()
                return true
            case .downArrow?, .rightArrow?:
                session.selectNext()
                return true
            default:
                if event.charactersIgnoringModifiers == " " {
                    session.toggleSelectedSlideInclusion()
                    return true
                }
                return false
            }
        }

        window.shouldCloseHandler = { [weak self] in
            self?.attemptCancel() ?? true
        }

        self.window = window
        self.session = session
        self.onDiscard = onDiscard

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    private func performExport(_ options: ReviewExportOptions,
                               using onExport: @escaping (ReviewExportOptions) async throws -> Void) {
        guard let session, !session.isExporting else { return }
        session.isExporting = true
        session.exportErrorMessage = nil

        Task { @MainActor [weak self] in
            do {
                try await onExport(options)
                session.isExporting = false
                self?.close()
            } catch {
                logger.error("Export failed: \(error.localizedDescription)")
                session.isExporting = false
                session.exportErrorMessage = error.localizedDescription
            }
        }
    }

    /// Asks for confirmation and discards the session. Returns true if the window was closed.
    @discardableResult
    private func attemptCancel() -> Bool {
        // Closing mid-export would race with the coordinator's cleanup of the temp directory.
        if session?.isExporting == true {
            NSSound.beep()
            return false
        }

        let alert = NSAlert()
        alert.messageText = LocalizationManager.shared.t("review.discard.title")
        alert.informativeText = LocalizationManager.shared.t("review.discard.body")
        alert.alertStyle = .warning
        alert.addButton(withTitle: LocalizationManager.shared.t("review.discard.confirm"))
        alert.addButton(withTitle: LocalizationManager.shared.t("button.cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        onDiscard?()
        close()
        return true
    }

    func close() {
        let window = self.window
        self.window = nil
        session = nil
        onDiscard = nil
        window?.shouldCloseHandler = nil
        window?.keyHandler = nil
        window?.close()
    }
}

/// Panel that routes Esc to the discard confirmation and handles list navigation keys
/// that the SwiftUI content did not consume.
final class ReviewPanel: NSPanel {
    /// Returns true if the key was handled.
    var keyHandler: ((NSEvent) -> Bool)?
    /// Returns true if the window may close (the handler closes it itself).
    var shouldCloseHandler: (() -> Bool)?

    override var canBecomeKey: Bool { true }

    override var worksWhenModal: Bool {
        get { true }
        set { }
    }

    override func performClose(_ sender: Any?) {
        if let handler = shouldCloseHandler {
            // The handler closes the window itself when confirmed.
            _ = handler()
        } else {
            super.performClose(sender)
        }
    }

    /// Esc arrives here when a focused view (e.g. the list) interprets it as cancelOperation.
    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            performClose(nil)
            return
        }
        if keyHandler?(event) == true { return }
        // Swallow other keys instead of calling super to avoid the system beep.
    }
}

struct ReviewExportOptions: Sendable {
    let slides: [SlideItem]
    let format: ExportFormat
    let destination: URL
}
