import AppKit
import Combine
import ScreenCaptureKit

/// Tracks whether Zoom is running, whether a meeting window is open, and the screen-capture permission.
/// Never touches capture state directly: Zoom quitting is reported through `onZoomTerminated`, and the
/// coordinator runs its normal stop path (#5).
@MainActor
final class ZoomMonitor {
    private let appState: AppState
    private var cancellables = Set<AnyCancellable>()
    private var isCheckingWindows = false

    /// Called on the main actor after Zoom terminates (after `isZoomRunning` became false).
    var onZoomTerminated: (() -> Void)?

    init(appState: AppState) {
        self.appState = appState
    }

    func start() {
        checkZoomWindowState()

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0.bundleIdentifier == ZoomWindowMatcher.bundleID }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.setZoomRunning(true)
                self?.checkZoomWindowState()
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .compactMap { $0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication }
            .filter { $0.bundleIdentifier == ZoomWindowMatcher.bundleID }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleZoomTerminated()
            }
            .store(in: &cancellables)

        // Periodic check for window / permission changes (also a safety net for missed notifications).
        Timer.publish(every: 2.0, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.checkZoomWindowState()
            }
            .store(in: &cancellables)
    }

    private static var isZoomProcessRunning: Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == ZoomWindowMatcher.bundleID && !$0.isTerminated
        }
    }

    private func setZoomRunning(_ running: Bool) {
        guard appState.isZoomRunning != running else { return }
        appState.isZoomRunning = running
        if !running { appState.isInMeeting = false }
        appState.notice = nil
    }

    private func handleZoomTerminated() {
        // Another Zoom process (e.g. a helper with the same bundle ID) may still be alive.
        guard !Self.isZoomProcessRunning else { return }
        let wasRunning = appState.isZoomRunning
        setZoomRunning(false)
        if wasRunning { onZoomTerminated?() }
    }

    private func checkZoomWindowState() {
        let hasPermission = CGPreflightScreenCaptureAccess()
        if hasPermission != appState.hasScreenCapturePermission {
            appState.hasScreenCapturePermission = hasPermission
        }

        // #1: derive "running" from the process list every tick instead of only at launch.
        let running = Self.isZoomProcessRunning
        if running {
            setZoomRunning(true)
        } else if appState.isZoomRunning {
            handleZoomTerminated()
        }

        guard running, hasPermission, !isCheckingWindows else { return }
        isCheckingWindows = true

        Task {
            defer { isCheckingWindows = false }
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
                  appState.isZoomRunning else { return }
            let inMeeting = ZoomWindowMatcher.hasMeetingWindow(in: content)
            if inMeeting != appState.isInMeeting {
                appState.isInMeeting = inMeeting
            }
        }
    }
}
