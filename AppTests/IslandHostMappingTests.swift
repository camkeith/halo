import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The island host's two pure mappings (fix-secure-field-history D5): a dictation failure to an island event, and a
/// fault to its notice. A password field must never read as a failed paste with a Paste action.
@MainActor struct IslandHostMappingTests {
    @Test func aPasswordFieldIsRefusedNotAFailedPaste() {
        #expect(IslandHost.event(for: .notInserted(.secureField, appName: "Safari"), app: nil) == .secureFieldRefused)
        #expect(IslandHost.event(for: .notInserted(.secureField, appName: nil), app: "Notes") == .secureFieldRefused)
    }

    @Test func otherReasonsStillOfferPaste() {
        #expect(
            IslandHost.event(for: .notInserted(.focusChanged, appName: "Safari"), app: nil)
                == .pasteFailed(appName: "Safari"))
        #expect(
            IslandHost.event(for: .copiedInstead(.couldNotType, appName: "Safari"), app: nil)
                == .pasteFailed(appName: "Safari"))
        #expect(IslandHost.event(for: .copiedInstead(.noTextField, appName: nil), app: nil) == .noTextField)
    }

    /// The clipboard rejection shows through the same step the host posts and arms for auto-dismiss, once per
    /// rejection: a refresh of the same rejection, or one without an id, shows nothing.
    @Test func aClipboardRejectionShowsOnceThroughTheArmedPath() {
        var machine = IslandMachine()
        let failure = DictationFailure.notInserted(.pasteboardRejected, appName: "Notes")
        let id = UUID()
        let step = IslandHost.failureStep(for: failure, app: nil, rejectionID: id, machine: &machine)
        #expect(step?.capture == .fault(.pasteboardRejected))
        #expect(IslandHost.failureStep(for: failure, app: nil, rejectionID: id, machine: &machine) == nil)
        var fresh = IslandMachine()
        #expect(IslandHost.failureStep(for: failure, app: nil, rejectionID: nil, machine: &fresh) == nil)
    }

    @Test func theSecureNoticeOnlyDismisses() {
        let notice = IslandHost.notice(for: .secureField, appName: "Safari", noFieldSaved: false, session: nil)
        #expect(notice.kind == .secureField)
        #expect(notice.title == "Not typed into a password field, and not kept.")
        #expect(notice.action == "OK")
        #expect(notice.effect == .dismiss)
    }

    @Test func couldNotTypeStillPastes() {
        let notice = IslandHost.notice(for: .couldNotType, appName: "Safari", noFieldSaved: false, session: nil)
        #expect(notice.title == "Couldn't type into Safari.")
        #expect(notice.action == "Paste")
        #expect(notice.effect == .paste)
    }
}
