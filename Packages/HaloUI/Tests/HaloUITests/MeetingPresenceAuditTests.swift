import Testing

@testable import HaloUI

/// Audit round 2 (add-notch-meetings D9): the offered call is identified by its process, so a relaunched call app
/// (same name, new pid) must redraw the dial, or the drawn "Record Zoom call" keeps the old pid and every click is
/// refused by the App's pid check until something else redraws.
@Suite struct MeetingPresenceAuditTests {
    @Test func aNewProcessForTheSameAppRedrawsTheOffer() {
        let zoom = MeetingPresence(offerAppName: "Zoom", offerPID: 900)
        #expect(MeetingPresence(offerAppName: "Zoom", offerPID: 901).changesUntimedForm(from: zoom))
        #expect(!zoom.changesUntimedForm(from: zoom))
    }

    /// The rest dial's offer slot follows the pid, so the host's committed-dial check refuses a click drawn for the
    /// old process.
    @Test func theOfferSlotFollowsTheProcess() {
        let old = DialCatalog.slots(
            for: DialInputs(layout: .rest, record: DialInputs.Record(offerAppName: "Zoom", offerPID: 900)))
        let new = DialCatalog.slots(
            for: DialInputs(layout: .rest, record: DialInputs.Record(offerAppName: "Zoom", offerPID: 901)))
        #expect(old[3]?.action == .recordOffer(pid: 900, appName: "Zoom"))
        #expect(new[3]?.action == .recordOffer(pid: 901, appName: "Zoom"))
        #expect(old[3]?.label == new[3]?.label)
    }
}
