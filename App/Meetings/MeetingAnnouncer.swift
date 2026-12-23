import AppKit
import HaloUI

/// VoiceOver announcements for meetings (add-meeting-capture D15). The bar is a non-activating panel, so every
/// meeting state change is announced here; every notice, the call offer included, is a toast that the notice center
/// announces once, at the priority `announcement(for:)` gives (#116, add-notch-meetings D10); live captions never are
/// (the meeting view's "Read latest caption" rotor action reads them on demand). `post` is the seam: live it posts
/// `announcementRequested`, tests record.
struct MeetingAnnouncer {
    enum Priority: Sendable, Equatable {
        case high
        case medium
    }

    /// A meeting state change worth announcing.
    enum Change: Sendable, Equatable {
        case started
        case paused
    }

    let post: @MainActor (String, Priority) -> Void

    @MainActor static let live = MeetingAnnouncer { text, priority in
        let level: NSAccessibilityPriorityLevel = priority == .high ? .high : .medium
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: level.rawValue])
    }

    @MainActor func announce(_ change: Change) {
        switch change {
        case .started: post("Recording started", .medium)
        case .paused: post("Recording paused", .medium)
        }
    }

    /// Copy Message uses the same spoken confirmation as the other Copy controls (issue #92).
    @MainActor func announceCopied() {
        post(DictationsCopy.copied, .medium)
    }

    /// What VoiceOver says for a notice: stops and the silent call audio are high priority, the rest medium. The
    /// notice center speaks every meeting notice from its toast, so nothing here posts one (add-notch-meetings D10);
    /// `MeetingToasts` reads this to pick each toast's role and the offer's own sentence.
    static func announcement(for notice: MeetingNotice) -> (String, Priority) {
        switch notice {
        case .stopped:
            let resume = notice.actions.contains(.resume) ? " Resume is available for 2 minutes." : ""
            return (notice.message + resume, .high)
        case .othersSilent, .microphoneUnavailable:
            return (notice.message, .high)
        case .offer(let appName):
            return ("\(appName) is using your mic. Record from the Halo menu or press Option-Command-R.", .medium)
        case .consentReminder:
            return ("Recording. \(notice.message)", .medium)
        case .othersUnavailable, .recovered, .diskLow, .diskTooLow, .presentingHint:
            return (notice.message, .medium)
        }
    }
}
