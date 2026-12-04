import SwiftUI

@main
struct PeekDockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(coordinator: appDelegate.coordinator)
                .environment(LocalizationManager.shared)
        } label: {
            Image(systemName: "eye.circle")
        }
        .menuBarExtraStyle(.menu)
    }
}

private let onboardingCompletedKey = "dev.kemnix.peekdock.hasCompletedOnboarding"
private let onboardingAgreedToTermsKey = "dev.kemnix.peekdock.hasAgreedToTerms"

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = AppCoordinator()
    private let notchWindow = NotchWindowController()
    private let onboardingWindow = OnboardingWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Unit tests are hosted in the app; don't start monitoring or show any windows for them.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }

        coordinator.start()

        let defaults = UserDefaults.standard
        let completedOnboarding = defaults.bool(forKey: onboardingCompletedKey)
        let agreedToTerms = defaults.bool(forKey: onboardingAgreedToTermsKey)
        let hasPermission = CGPreflightScreenCaptureAccess()

        if !completedOnboarding {
            showNotch()
            onboardingWindow.onFinish = {
                defaults.set(true, forKey: onboardingCompletedKey)
                defaults.removeObject(forKey: onboardingAgreedToTermsKey)
            }
            onboardingWindow.show(startStep: resumeStep(agreedToTerms: agreedToTerms, hasPermission: hasPermission))
        } else if !hasPermission {
            showNotch()
            onboardingWindow.onFinish = {}
            onboardingWindow.show(startStep: .permission)
        } else {
            showNotch()
            // Only offer leftovers when onboarding isn't competing for attention; otherwise next launch.
            DispatchQueue.main.async { [coordinator] in
                coordinator.offerLeftoverSessions()
            }
        }
    }

    /// #5: quitting during a capture, while a stop is still saving, or during an export asks first, then
    /// lets that work finish (stopping a running capture through the normal stop path) before quitting.
    /// Captured sessions are offered for review on the next launch; no review window opens while quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let blocker = coordinator.quitBlocker else { return .terminateNow }

        let prefix: String
        switch blocker {
        case .capturing: prefix = "quit.capturing"
        case .finishingCapture: prefix = "quit.finishing"
        case .exporting: prefix = "quit.exporting"
        }

        let l10n = LocalizationManager.shared
        let alert = NSAlert()
        alert.messageText = l10n.t("\(prefix).title")
        alert.informativeText = l10n.t("\(prefix).body")
        alert.alertStyle = .warning
        alert.addButton(withTitle: l10n.t("\(prefix).confirm"))
        alert.addButton(withTitle: l10n.t("button.cancel"))

        coordinator.beginQuitConfirmation()
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            coordinator.cancelQuit()
            return .terminateCancel
        }

        Task { [coordinator] in
            await coordinator.prepareForTermination()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    private func resumeStep(agreedToTerms: Bool, hasPermission: Bool) -> OnboardingStep {
        if agreedToTerms && hasPermission { return .tutorial }
        if agreedToTerms { return .permission }
        return .welcome
    }

    private func showNotch() {
        notchWindow.show(
            appState: coordinator.appState,
            onToggleCapture: { [weak self] in
                self?.coordinator.toggleCapture()
            }
        )
    }
}

struct MenuBarView: View {
    let coordinator: AppCoordinator
    @Environment(LocalizationManager.self) private var l10n

    var body: some View {
        Text(coordinator.appState.isZoomRunning ? l10n.t("menu.zoomRunning") : l10n.t("menu.zoomNotRunning"))

        if coordinator.appState.isCapturing {
            Text(l10n.t("menu.capturingCount", coordinator.appState.captureCount))
        }

        Divider()

        Button(coordinator.appState.isCapturing ? l10n.t("menu.stopCapture") : l10n.t("menu.startCapture")) {
            coordinator.toggleCapture()
        }
        .disabled(coordinator.appState.isFinishingCapture
                  || (!coordinator.appState.isCapturing && !coordinator.appState.isZoomRunning))

        Divider()

        Menu(l10n.t("menu.language")) {
            ForEach(LocalizationManager.supportedLanguages, id: \.code) { lang in
                Button {
                    l10n.language = lang.code
                } label: {
                    HStack {
                        Text(lang.label)
                        if l10n.language == lang.code {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }

        Divider()

        Button(l10n.t("button.quit")) {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
