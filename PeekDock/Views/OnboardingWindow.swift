import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController {
    private var window: OnboardingWindow?
    var onFinish: (() -> Void)?

    func show(startStep: OnboardingStep = .welcome) {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = OnboardingView(
            startStep: startStep,
            onFinish: { [weak self] in self?.finish() },
            onClose: { [weak self] in self?.close() }
        )
        .environment(LocalizationManager.shared)

        let hostingView = NSHostingView(rootView: rootView)

        let windowWidth: CGFloat = 560
        let windowHeight: CGFloat = 420

        // Center on the screen under the mouse pointer (NSScreen.main follows the key window,
        // which is unrelated for a menu-bar app that has just launched).
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let rect = NSRect(
            x: visible.midX - windowWidth / 2,
            y: visible.midY - windowHeight / 2,
            width: windowWidth,
            height: windowHeight
        )

        let window = OnboardingWindow(
            contentRect: rect,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.level = .normal
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = window
    }

    private func finish() {
        close()
        onFinish?()
    }

    /// Hides the onboarding without marking it finished; it is shown again on next launch.
    func close() {
        window?.orderOut(nil)
        window = nil
    }
}

final class OnboardingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}
