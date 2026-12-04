import AppKit
import SwiftUI

// MARK: - Layout

/// Geometry of the notch indicator for one screen configuration.
///
/// On a Mac with a notch, the panel covers the notch (slightly overhanging its edges) plus an
/// eye area to its right. Without a notch (external display only, clamshell mode, older Macs),
/// a small pill holding just the eyes hangs from the top center of the menu-bar screen and
/// widens into the same drawer when expanded.
struct NotchLayout: Equatable {
    /// Whether the panel is attached to a physical notch.
    var hasNotch: Bool
    /// Width of the black fill to the left of the eyes (the notch plus overhang; 0 without a notch).
    var notchFillWidth: CGFloat
    /// Height of the collapsed top row (the notch height, or the menu-bar height as a fallback).
    var topRowHeight: CGFloat

    static let eyeAreaWidth: CGFloat = 64
    static let drawerHeight: CGFloat = 48
    /// Overhang on each side of the physical notch so its edges are fully covered.
    static let notchOverhang: CGFloat = 2
    /// Panel width used without a notch (same as the original fixed layout: 92 * 2 + 64).
    static let fallbackPanelWidth: CGFloat = 248
    /// Width of the collapsed pill without a notch.
    static let fallbackPillWidth: CGFloat = eyeAreaWidth + 16

    var panelWidth: CGFloat {
        hasNotch ? notchFillWidth + Self.eyeAreaWidth : Self.fallbackPanelWidth
    }
    var panelHeight: CGFloat { topRowHeight + Self.drawerHeight }
    var collapsedWidth: CGFloat { hasNotch ? panelWidth : Self.fallbackPillWidth }

    /// The collapsed top-row rect inside a panel frame (AppKit coordinates, bottom-left origin).
    func collapsedRect(inPanelFrame pf: NSRect) -> NSRect {
        NSRect(x: pf.midX - collapsedWidth / 2, y: pf.maxY - topRowHeight,
               width: collapsedWidth, height: topRowHeight)
    }

    /// The screen to attach to: the built-in display with a notch if it is connected and
    /// active, otherwise the menu-bar screen (`NSScreen.screens.first`).
    /// `NSScreen.main` is deliberately not used: it follows the key window.
    @MainActor static func preferredScreen() -> NSScreen? {
        NSScreen.screens.first(where: { hasNotch($0) }) ?? NSScreen.screens.first
    }

    @MainActor static func hasNotch(_ screen: NSScreen) -> Bool {
        screen.safeAreaInsets.top > 0
            && screen.auxiliaryTopLeftArea != nil
            && screen.auxiliaryTopRightArea != nil
    }

    /// Layout and panel frame (screen coordinates) for `screen`.
    @MainActor static func make(for screen: NSScreen) -> (layout: NotchLayout, frame: NSRect) {
        let sf = screen.frame
        if hasNotch(screen),
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            // The notch is the gap between the two unobscured top areas.
            let notchWidth = max(0, sf.width - left.width - right.width)
            let layout = NotchLayout(
                hasNotch: true,
                notchFillWidth: notchWidth + notchOverhang * 2,
                topRowHeight: screen.safeAreaInsets.top
            )
            let x = sf.minX + left.width - notchOverhang
            return (layout, NSRect(x: x, y: sf.maxY - layout.panelHeight,
                                   width: layout.panelWidth, height: layout.panelHeight))
        }

        // No notch: hang a pill from the top center, about as tall as the menu bar.
        let menuBarHeight = sf.maxY - screen.visibleFrame.maxY
        let layout = NotchLayout(
            hasNotch: false,
            notchFillWidth: 0,
            topRowHeight: min(max(menuBarHeight, 24), 32)
        )
        return (layout, NSRect(x: sf.midX - layout.panelWidth / 2, y: sf.maxY - layout.panelHeight,
                               width: layout.panelWidth, height: layout.panelHeight))
    }
}

// MARK: - Window controller

@MainActor
final class NotchWindowController {
    private var panel: NSPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var viewModel: NotchViewModel?

    func show(appState: AppState, onToggleCapture: @escaping () -> Void) {
        guard panel == nil else { return }
        guard let screen = NotchLayout.preferredScreen() else { return }

        let (layout, frame) = NotchLayout.make(for: screen)
        let vm = NotchViewModel(appState: appState, layout: layout)
        self.viewModel = vm

        let rootView = NotchUnifiedView(vm: vm, appState: appState, onToggleCapture: onToggleCapture)
            .environment(LocalizationManager.shared)
        let hosting = NSHostingView(rootView: rootView)
        // The panel frame is managed here; don't let the SwiftUI content resize the panel.
        hosting.sizingOptions = []

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.contentView = hosting
        p.setFrame(frame, display: false)
        p.orderFrontRegardless()
        self.panel = p

        // Hover: only trigger on the top row (eye area). Both monitors run on the main thread.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateHover() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated { self?.updateHover() }
            return event
        }

        // Displays connected/disconnected, resolution changed, lid closed/opened, ...
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reposition() }
        }
    }

    func close() {
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        panel?.orderOut(nil); panel?.contentView = nil; panel = nil; viewModel = nil
    }

    /// Re-attaches the panel to the right screen after the display configuration changed.
    private func reposition() {
        guard let panel, let vm = viewModel,
              let screen = NotchLayout.preferredScreen() else { return }
        let (layout, frame) = NotchLayout.make(for: screen)
        if vm.layout != layout { vm.layout = layout }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.orderFrontRegardless()
    }

    private func updateHover() {
        guard let vm = viewModel, let panel else { return }
        let mouse = NSEvent.mouseLocation
        let pf = panel.frame

        // The collapsed top row (notch bar with eyes, or the pill without a notch)
        let inTopRow = vm.layout.collapsedRect(inPanelFrame: pf).contains(mouse)
        // Keep expanded while the cursor is anywhere in the (expanded) panel
        let inExpandedPanel = vm.isExpanded && pf.contains(mouse)
        let shouldReceiveEvents = inTopRow || inExpandedPanel

        if vm.isHovering != shouldReceiveEvents {
            vm.isHovering = shouldReceiveEvents
        }
        if panel.ignoresMouseEvents == shouldReceiveEvents {
            panel.ignoresMouseEvents = !shouldReceiveEvents
        }
    }
}

// MARK: - ViewModel

@MainActor
@Observable
final class NotchViewModel {
    /// Raw hover state, updated by the window controller on mouse moves.
    var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            hoverChanged()
        }
    }
    var layout: NotchLayout

    /// Hover-driven expansion. Turns on immediately and off after a short delay, so briefly
    /// leaving the panel (e.g. overshooting the drawer buttons) doesn't collapse it.
    private var hoverExpanded = false
    @ObservationIgnored private var collapseTask: DispatchWorkItem?
    private static let collapseDelay: TimeInterval = 0.3

    private let appState: AppState

    init(appState: AppState, layout: NotchLayout) {
        self.appState = appState
        self.layout = layout
    }

    var isExpanded: Bool { appState.isCapturing || hoverExpanded }

    private func hoverChanged() {
        collapseTask?.cancel()
        collapseTask = nil
        if isHovering {
            hoverExpanded = true
        } else {
            let task = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isHovering else { return }
                    self.hoverExpanded = false
                }
            }
            collapseTask = task
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.collapseDelay, execute: task)
        }
    }
}

// MARK: - Unified View

struct NotchUnifiedView: View {
    let vm: NotchViewModel
    let appState: AppState
    let onToggleCapture: () -> Void
    @Environment(LocalizationManager.self) private var l10n

    private var eyeState: EyeState {
        if appState.isCapturing { return .active }
        if appState.isZoomRunning { return .focused }
        return .idle
    }

    var body: some View {
        VStack(spacing: 0) {
            // ── Top row: notch fill + eyes (fixed, never moves) ──
            topRow
                .frame(height: vm.layout.topRowHeight)

            // ── Drawer ──
            if vm.isExpanded {
                drawer
                    .frame(height: NotchLayout.drawerHeight)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black)
        .clipShape(NotchShape(layout: vm.layout, expanded: vm.isExpanded))
        .animation(.spring(duration: 0.3, bounce: 0.1), value: vm.isExpanded)
    }

    private var topRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                EyeAnimationView(state: eyeState)
                if appState.isCapturing {
                    Circle()
                        .fill(.red)
                        .frame(width: 6, height: 6)
                        .padding(.leading, 5)
                        .shadow(color: .red.opacity(0.8), radius: 3)
                }
            }
            .frame(width: NotchLayout.eyeAreaWidth)
            // Without a notch the eyes sit in a centered pill instead of right of the notch.
            if !vm.layout.hasNotch { Spacer(minLength: 0) }
        }
    }

    private var drawer: some View {
        HStack(spacing: 8) {
            if appState.isCapturing, let thumb = appState.lastCapturedImage {
                // Slide thumbnail preview
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(l10n.t("notch.slidesCount", appState.captureCount))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(appState.timeSinceLastCapture)
                            .font(.system(size: 8))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .lineLimit(1)
            } else {
                // Status text (non-capturing state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(appState.statusMessage)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                if needsPermission {
                    // Capture can't work without Screen Recording permission: offer the fix instead of a dead button.
                    Button(action: Self.openScreenRecordingSettings) {
                        Text(l10n.t("notch.grantPermission"))
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.8))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(l10n.t("notch.grantPermission.help"))
                } else {
                Button(action: onToggleCapture) {
                    Text(buttonLabel)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(buttonColor)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isButtonEnabled)
                .opacity(isButtonEnabled ? 1.0 : 0.4)
                }

                if !appState.isCapturing {
                    Button(action: {
                        NSApplication.shared.terminate(nil)
                    }) {
                        Text(l10n.t("button.quit"))
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.red.opacity(0.3))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var buttonLabel: String {
        if appState.isSelectingRegion { return l10n.t("notch.selecting") }
        if appState.isCapturing { return l10n.t("notch.stop") }
        return l10n.t("notch.capture")
    }

    private var buttonColor: Color {
        if appState.isSelectingRegion { return .orange.opacity(0.8) }
        if appState.isCapturing { return .red.opacity(0.8) }
        if appState.isInMeeting { return .green.opacity(0.8) }
        return .gray.opacity(0.8)
    }

    /// Not capturing and Screen Recording permission is missing.
    private var needsPermission: Bool {
        !appState.hasScreenCapturePermission && !appState.isCapturing && !appState.isFinishingCapture
    }

    private static func openScreenRecordingSettings() {
        // Registers the app in the Screen Recording list (and shows the system prompt the first time).
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private var isButtonEnabled: Bool {
        appState.isZoomRunning && appState.hasScreenCapturePermission && !appState.isSelectingRegion
            && !appState.isFinishingCapture
    }
}

// MARK: - Shape

/// Black fill hanging from the top edge with rounded bottom corners. Collapsed, it covers only
/// the top row (and, without a notch, only the centered pill); expanded, it covers the drawer too.
struct NotchShape: Shape {
    var contentHeight: CGFloat
    var horizontalInset: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(contentHeight, horizontalInset) }
        set { contentHeight = newValue.first; horizontalInset = newValue.second }
    }

    init(layout: NotchLayout, expanded: Bool) {
        self.contentHeight = expanded ? layout.panelHeight : layout.topRowHeight
        self.horizontalInset = expanded ? 0 : (layout.panelWidth - layout.collapsedWidth) / 2
    }

    func path(in rect: CGRect) -> Path {
        let h = contentHeight
        let minX = rect.minX + horizontalInset
        let maxX = rect.maxX - horizontalInset
        let r: CGFloat = min(14, h / 2, (maxX - minX) / 2)
        var p = Path()
        p.move(to: CGPoint(x: minX, y: rect.minY))
        p.addLine(to: CGPoint(x: maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: maxX, y: rect.minY + h - r))
        p.addQuadCurve(to: CGPoint(x: maxX - r, y: rect.minY + h),
                       control: CGPoint(x: maxX, y: rect.minY + h))
        p.addLine(to: CGPoint(x: minX + r, y: rect.minY + h))
        p.addQuadCurve(to: CGPoint(x: minX, y: rect.minY + h - r),
                       control: CGPoint(x: minX, y: rect.minY + h))
        p.closeSubpath()
        return p
    }
}
