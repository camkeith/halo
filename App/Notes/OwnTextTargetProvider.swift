import AppKit
import HaloPlatform
import HaloUI

/// A note editor as Halo's in-process dictation target (add-notes-editor D8): `HaloTextView.insert(_:)` inserts the
/// words as first-party text and one Undo, or queues them while a Halo write holds the note or an input method
/// composes (then the dictation settles as inserted but unverified). HaloUI does not depend
/// on HaloPlatform, so the App adapts the view here.
final class NoteDictationTarget: OwnTextTarget {
    let view: HaloTextView

    init(view: HaloTextView) {
        self.view = view
    }

    func insert(_ text: String) -> OwnTextLanding {
        view.insert(text) ? .inserted : .pending
    }
}

/// The in-process dictation target (D8): the key window's first responder when Halo is the active app and it is a
/// note editor in source mode that takes text now or after a Halo write (busy). `TextInserter.ownTarget` asks it
/// first, before the control-scope check, the planner and any pasteboard write.
enum OwnTextTargetProvider {
    @MainActor static func current(application: NSApplication = NSApp) -> (any OwnTextTarget)? {
        guard application.isActive, let window = application.keyWindow else { return nil }
        return target(window.firstResponder)
    }

    /// `responder` as a target: an editable or busy note editor that is not a Reading view.
    @MainActor static func target(_ responder: NSResponder?) -> (any OwnTextTarget)? {
        guard let view = responder as? HaloTextView, view.readingRenderer == nil, view.isEditable || view.isBusy
        else { return nil }
        return NoteDictationTarget(view: view)
    }
}
