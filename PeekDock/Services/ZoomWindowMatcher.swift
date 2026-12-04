import ScreenCaptureKit

/// Single source of truth for "which Zoom window is the meeting" (#10).
/// Used by both `ZoomMonitor` (isInMeeting) and `ScreenCaptureManager` (which window to capture).
enum ZoomWindowMatcher {
    static let bundleID = "us.zoom.xos"

    /// Windows smaller than this (toolbars, popovers) are never considered.
    static let minimumWindowSize: CGFloat = 200

    /// Title fragments that identify a meeting / webinar / screen-share window (case-insensitive).
    /// e.g. "Zoom Meeting", "Zoom ミーティング", "Zoom Webinar", "Zoom ウェビナー", "… の画面共有".
    static let meetingKeywords = [
        "meeting", "ミーティング", "会議",
        "webinar", "ウェビナー",
        "share", "共有",
    ]

    /// Dialogs whose titles contain a meeting keyword but are not a meeting ("Join Meeting", "Schedule Meeting", …).
    static let nonMeetingKeywords = [
        "join", "参加する",
        "schedule", "スケジュール",
        "settings", "preferences", "設定",
    ]

    /// Zoom windows never chosen by the size-based fallback (home, chat, contacts, …).
    static let excludedKeywords = nonMeetingKeywords + [
        "workplace", "home", "ホーム",
        "chat", "チャット",
        "contacts", "連絡先",
    ]

    static func isMeetingTitle(_ title: String?) -> Bool {
        guard let title, !title.isEmpty else { return false }
        if nonMeetingKeywords.contains(where: { title.localizedCaseInsensitiveContains($0) }) { return false }
        return meetingKeywords.contains { title.localizedCaseInsensitiveContains($0) }
    }

    static func isExcludedTitle(_ title: String?) -> Bool {
        guard let title else { return false }
        return excludedKeywords.contains { title.localizedCaseInsensitiveContains($0) }
    }

    /// On-screen Zoom windows large enough to hold slides.
    static func zoomWindows(in content: SCShareableContent) -> [SCWindow] {
        content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID
                && $0.isOnScreen
                && $0.frame.width > minimumWindowSize
                && $0.frame.height > minimumWindowSize
        }
    }

    static func hasMeetingWindow(in content: SCShareableContent) -> Bool {
        zoomWindows(in: content).contains { isMeetingTitle($0.title) }
    }

    /// The window to capture: the largest meeting window, else the largest non-excluded Zoom window.
    static func bestCaptureWindow(in content: SCShareableContent) -> SCWindow? {
        let windows = zoomWindows(in: content)
        let byArea: (SCWindow, SCWindow) -> Bool = {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }
        if let meeting = windows.filter({ isMeetingTitle($0.title) }).max(by: byArea) {
            return meeting
        }
        let nonExcluded = windows.filter { !isExcludedTitle($0.title) }
        return (nonExcluded.isEmpty ? windows : nonExcluded).max(by: byArea)
    }
}
