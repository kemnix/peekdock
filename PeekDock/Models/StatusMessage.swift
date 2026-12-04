import Foundation

/// A status line shown in the notch, stored as a key (plus arguments) rather than a translated string,
/// so that switching the app language re-renders it in the new language (#14).
enum StatusMessage {
    // Ambient states (derived from AppState when there is no transient notice)
    case waitingForZoom
    case zoomActive
    case capturing
    case selectArea
    case finishingCapture

    // Transient notices set by the coordinator
    case zoomNotRunning
    case permissionRequired
    case reviewOpen
    case exportCompleted
    case noSlidesCaptured
    case stoppedZoomQuit
    case stoppedWindowClosed
    case reviewFailed
    case snapshotFailed(any Error)
    case captureFailed(any Error)
    case streamStopped(any Error)
    case exportFailed(any Error)

    /// Translated text. Reads `LocalizationManager.shared.language`, so SwiftUI views that render this
    /// re-evaluate when the language changes. Error descriptions are also resolved at render time.
    @MainActor
    var localized: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .waitingForZoom: return l10n.t("status.waitingForZoom")
        case .zoomActive: return l10n.t("status.zoomActive")
        case .capturing: return l10n.t("status.capturing")
        case .selectArea: return l10n.t("status.selectArea")
        case .finishingCapture: return l10n.t("status.finishingCapture")
        case .zoomNotRunning: return l10n.t("status.zoomNotRunning")
        case .permissionRequired: return l10n.t("status.permissionRequired")
        case .reviewOpen: return l10n.t("status.reviewOpen")
        case .exportCompleted: return l10n.t("status.exportCompleted")
        case .noSlidesCaptured: return l10n.t("status.noSlidesCaptured")
        case .stoppedZoomQuit: return l10n.t("status.stoppedZoomQuit")
        case .stoppedWindowClosed: return l10n.t("status.stoppedWindowClosed")
        case .reviewFailed: return l10n.t("status.reviewFailed")
        case .snapshotFailed(let error): return l10n.t("status.snapshotFailed", error.localizedDescription)
        case .captureFailed(let error): return l10n.t("status.captureFailed", error.localizedDescription)
        case .streamStopped(let error): return l10n.t("status.streamStopped", error.localizedDescription)
        case .exportFailed(let error): return l10n.t("status.exportFailed", error.localizedDescription)
        }
    }
}

/// Localizes `key` for an error description. Uses the in-app language on the main thread; off the main
/// thread (e.g. when an error is logged on the capture queue) falls back to the system language instead of
/// touching the main-actor-isolated `LocalizationManager`.
func localizedErrorDescription(_ key: String) -> String {
    if Thread.isMainThread {
        return MainActor.assumeIsolated { LocalizationManager.shared.t(key) }
    }
    return Bundle.main.localizedString(forKey: key, value: key, table: nil)
}
