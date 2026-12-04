import Foundation
import SwiftUI
import AppKit

@MainActor
@Observable
final class AppState {
    var isZoomRunning = false
    var isInMeeting = false
    var isCapturing = false
    var lastCaptureTime: Date?
    var captureCount = 0
    var hasScreenCapturePermission = false
    var isSelectingRegion = false

    /// True between pressing Stop and the session being finalized (stream stopped, pending saves written).
    var isFinishingCapture = false

    /// A transient message (error, export result, …) that overrides the ambient status.
    /// Cleared by the coordinator / Zoom monitor whenever the capture or Zoom state changes.
    var notice: StatusMessage?

    /// The status shown in the notch, translated at access time (#14), so a language switch updates it.
    var status: StatusMessage {
        if let notice { return notice }
        if isFinishingCapture { return .finishingCapture }
        if isSelectingRegion { return .selectArea }
        if isCapturing { return .capturing }
        // Without Screen Recording permission nothing can be captured; say so instead of "Zoom Active".
        if !hasScreenCapturePermission { return .permissionRequired }
        return isZoomRunning ? .zoomActive : .waitingForZoom
    }

    /// Translated status string (read by the notch view).
    var statusMessage: String { status.localized }

    /// Thumbnail of the last captured slide for preview.
    var lastCapturedImage: NSImage?

    var timeSinceLastCapture: String {
        guard let last = lastCaptureTime else { return "—" }
        let interval = Date().timeIntervalSince(last)
        if interval < 60 {
            return LocalizationManager.shared.t("time.secondsAgo", Int(interval))
        } else {
            return LocalizationManager.shared.t("time.minutesAgo", Int(interval / 60))
        }
    }
}
