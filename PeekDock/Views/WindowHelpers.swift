import AppKit
import Observation

extension NSScreen {
    /// Screen for a newly opened window: the one under the mouse pointer, falling back to the key screen,
    /// then the menu-bar screen. Nil only when no screen is attached at all.
    @MainActor static var preferredForNewWindow: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}

extension NSWindow {
    /// Sets the title to `LocalizationManager.shared.t(key)` and keeps it updated when the app language changes.
    /// The observation ends once the window has been deallocated.
    @MainActor func bindLocalizedTitle(_ key: String) {
        withObservationTracking {
            title = LocalizationManager.shared.t(key)
        } onChange: { [weak self] in
            // onChange runs before the new value is stored; re-read (and re-register) afterwards.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.bindLocalizedTitle(key)
                }
            }
        }
    }
}
