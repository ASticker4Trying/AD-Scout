import UIKit

/// VoiceOver announcements for changes that happen
/// silently on screen — a verdict arriving, an episode
/// being ticked, a check finishing, a row being deleted.
/// Without these, a VoiceOver user can only discover the
/// change by re-swiping the whole screen. (Audit F11:
/// the shared helper every other 1.5 fix uses.)
enum Announce {
    static func post(_ message: String) {
        DispatchQueue.main.async {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }

    /// Tell VoiceOver a new screen has taken over (2.6):
    /// the system-level "the screen changed" signal, so
    /// focus moves to the new page instead of lingering
    /// on the covered one.
    static func screenChanged(_ message: String) {
        DispatchQueue.main.async {
            UIAccessibility.post(notification: .screenChanged, argument: message)
        }
    }
}
