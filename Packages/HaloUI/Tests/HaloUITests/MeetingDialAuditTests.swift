import Foundation
import Testing

@testable import HaloUI

/// Audit gap tests for the meeting dial (add-notch-meetings D8, D9): mutants of `DialCatalog` that the change's own
/// `DialCatalogTests` let survive.
@Suite struct MeetingDialAuditTests {
    private static func last(cleaned: Bool = true) -> LastDictationInput {
        LastDictationInput(
            status: .pasteable(prefix: nil), cleanedDiffers: cleaned, destination: "Slack", time: "14:02", endedAt: 0)
    }

    private static func meeting(paused: Bool, record: DialInputs.Record? = DialInputs.Record()) -> DialInputs {
        DialInputs(
            layout: .meeting(paused: paused), lastDictation: last(), showRecent: true, shelfRowCount: 2,
            frontmostApp: "Safari", chords: DialInputs.Chords(recordMeeting: "\u{2325}\u{2318}R"), record: record)
    }

    /// A paused meeting's dial keeps Stop, Open meeting and Start dictation in their slots (D8). Mutant: Stop or Open
    /// dropped while paused survived `theMeetingDialHasPauseFirstAndNoRecent`, which lists ids only while recording.
    @Test func thePausedDialKeepsEveryControl() {
        let paused = DialCatalog.slots(for: Self.meeting(paused: true))
        #expect(
            paused.map { $0?.id } == [.pauseMeeting, .recordMeeting, .openMeeting, nil, .start, .captions, nil, .more])
        #expect(paused[0]?.action == .resumeMeeting)
        #expect(paused[1]?.action == .stopMeeting)
        #expect(paused[1]?.label == "Stop recording")
        #expect(paused[2]?.action == .openMeeting)
        #expect(paused.compactMap { $0 }.filter(\.primary).map(\.id) == [.pauseMeeting])
    }

    /// The meeting dial never offers the call or Record meeting: an offer that is still set while a meeting is open
    /// (the App clears it, but the catalog must not depend on that) does not put "Record Zoom call" in the dial.
    @Test func theMeetingDialIgnoresAnOffer() {
        for paused in [false, true] {
            let slots = DialCatalog.slots(
                for: Self.meeting(paused: paused, record: DialInputs.Record(offerAppName: "Zoom")))
            #expect(!slots.contains { if case .recordOffer? = $0?.action { true } else { false } })
            #expect(!slots.contains { $0?.action == .startMeeting })
            #expect(slots.filter { $0?.action == .stopMeeting }.count == 1)
            #expect(slots[1]?.label == "Stop recording")
        }
    }

    /// Every meeting control is enabled with a symbol and a label, and only Open meeting would activate Halo (the
    /// dial's other controls are the status menu's non-activating actions). No paste or copy rides over a meeting.
    @Test func theMeetingDialHasNoDeadOrTranscriptControl() {
        for paused in [false, true] {
            for slot in DialCatalog.slots(for: Self.meeting(paused: paused)).compactMap({ $0 }) {
                #expect(slot.enabled, "\(slot.id)")
                #expect(!slot.symbol.isEmpty && !slot.label.isEmpty, "\(slot.id)")
                #expect(slot.alternate == nil, "\(slot.id) has no Option-click over a meeting")
                switch slot.action {
                case .pasteLast, .copyLast, .pasteLastAsSpoken, .copyLastAsSpoken, .toggleRecent:
                    Issue.record("\(slot.id) acts on the last dictation over a meeting")
                default: break
                }
            }
        }
    }

    /// Option-click only matters on Paste and Copy at rest: Record meeting, the offer and Start have no alternate, so
    /// an Option-click on them runs the plain action.
    @Test func optionClickOnRecordMeetingIsAPlainClick() {
        for offer in [nil, "Zoom"] {
            var inputs = DialInputs(
                layout: .rest, lastDictation: Self.last(), frontmostApp: "Safari",
                record: DialInputs.Record(offerAppName: offer))
            inputs.historyOn = true
            let slots = DialCatalog.slots(for: inputs)
            let record = slots[3]
            #expect(record?.alternate == nil)
            #expect(record?.action(option: true) == record?.action)
            #expect(slots[0]?.action(option: true) == .startDictation)
        }
    }

    /// The swap guard compares slot actions, so every change of what a meeting control does must change its action
    /// (audit findings B1 and B3, fixed): Pause and Resume differ, two offered calls differ by app and by process,
    /// and Record meeting at rest never shares an action with Stop recording.
    @Test func actionsTheSwapGuardCanTellApart() {
        let recording = DialCatalog.slots(for: Self.meeting(paused: false)).map { $0?.action }
        let paused = DialCatalog.slots(for: Self.meeting(paused: true)).map { $0?.action }
        #expect(recording != paused, "pause to resume arms the swap guard")
        var zoom = DialInputs(layout: .rest, record: DialInputs.Record(offerAppName: "Zoom", offerPID: 900))
        let zoomActions = DialCatalog.slots(for: zoom).map { $0?.action }
        zoom.record = DialInputs.Record(offerAppName: "Teams", offerPID: 901)
        #expect(DialCatalog.slots(for: zoom).map { $0?.action } != zoomActions, "Zoom to Teams arms the swap guard")
        zoom.record = DialInputs.Record(offerAppName: "Zoom", offerPID: 901)
        #expect(DialCatalog.slots(for: zoom).map { $0?.action } != zoomActions, "a second Zoom process is another call")
        let rest = DialCatalog.slots(for: DialInputs(layout: .rest, record: DialInputs.Record())).compactMap {
            $0?.action
        }
        #expect(!rest.contains(.stopMeeting))
        #expect(!recording.contains(.startMeeting))
    }
}
