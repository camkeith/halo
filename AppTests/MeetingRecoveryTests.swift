import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// Launch recovery of meetings (add-meeting-capture D6, D11): an interrupted meeting gets its final pass through a
/// fake service, the notice shows once, and Open asks the host to show that meeting.
@MainActor @Suite struct MeetingRecoveryTests {
    /// A meeting journaled for 3 s on both tracks and left open, as a crash leaves it; then the next launch's store.
    private func crashedMeeting(_ rig: MeetingRig) async throws -> (LocalStore, String) {
        let store = rig.temporary.store
        let id = try await store.createMeeting(
            createdAt: Date(), title: "Standup", sourceApp: "Zoom", inPerson: false, language: "en",
            calendarSeriesKey: nil, occurrenceDate: nil)
        for track in MeetingTrack.allCases {
            try await store.beginMeetingJournal(
                id: id, track: track, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
            for _ in 0..<3 {
                try await store.appendMeetingAudio(
                    id: id, track: track, samples: [Float](repeating: 0.1, count: 16_000))
            }
        }
        await store.close()
        return (try await rig.temporary.reopened(), id)
    }

    /// Open selects the meeting this launch recovered, not a newer one left interrupted by an earlier launch.
    @Test func recoveryOpensTheNewBatchEvenWhenAnOlderBatchHasANewerMeeting() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let prior = fixture.store
        let now = Date.now
        let recovered = try await prior.createMeeting(
            createdAt: now.addingTimeInterval(-120), title: "Recovered from this open", sourceApp: nil,
            inPerson: true, language: nil, calendarSeriesKey: nil, occurrenceDate: nil)
        let interrupted = try await prior.createMeeting(
            createdAt: now.addingTimeInterval(-60), title: "Already interrupted", sourceApp: nil,
            inPerson: true, language: nil, calendarSeriesKey: nil, occurrenceDate: nil)
        let processing = try await prior.createMeeting(
            createdAt: now, title: "Already processing", sourceApp: nil,
            inPerson: true, language: nil, calendarSeriesKey: nil, occurrenceDate: nil)
        try await prior.setMeetingState(id: interrupted, .interrupted)
        try await prior.setMeetingState(id: processing, .processing)
        await prior.close()

        let store = try await fixture.reopened()
        try #require(try await store.meetingIDs(in: [.interrupted]) == [recovered, interrupted])
        #expect(await store.lastMeetingRecoveryBatch == MeetingRecoveryBatch(count: 1, newestID: recovered))
        let postPass = MeetingPostPass(store: store, speech: FakeMeetingSpeech())
        var announced: [(Int, String)] = []
        let recovery = MeetingRecovery(store: store, postPass: postPass) { count, newestID in
            announced.append((count, newestID))
        }

        await recovery.run()
        await recovery.run()

        for id in [recovered, interrupted, processing] {
            #expect(try await store.meeting(id: id)?.state == .done)
        }
        #expect(announced.count == 1)
        #expect(announced.first?.0 == 1)
        #expect(announced.first?.1 == recovered)
        await store.close()
    }

    @Test func aRecoveredMeetingGetsItsFinalTranscriptAndOneNotice() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let (store, id) = try await crashedMeeting(rig)
        #expect(await store.lastMeetingRecoveryCount == 1)
        #expect(try await store.meeting(id: id)?.state == .interrupted)
        let postPass = MeetingPostPass(store: store, speech: rig.speech)
        var announced: [(Int, String)] = []
        let recovery = MeetingRecovery(store: store, postPass: postPass) { count, newest in
            announced.append((count, newest))
            rig.coordinator.showRecovered(count: count, newestID: newest)
        }
        await recovery.run()

        let record = try #require(try await store.meeting(id: id))
        #expect(record.state == .done)
        let segments = try await store.meetingSegments(id: id)
        #expect(Set(segments.map(\.text)) == ["final me", "final others"])
        #expect(segments.allSatisfy { $0.pass == .final })
        #expect(announced.count == 1)
        #expect(announced.first?.0 == 1)
        #expect(rig.notices == [.recovered(count: 1)])
        #expect(MeetingNotice.recovered(count: 1).message == "Recovered 1 meeting.")
        #expect(MeetingNotice.recovered(count: 2).message == "Recovered 2 meetings.")
        #expect(MeetingNotice.recovered(count: 1).actions == [.open])
        // A toast (#116) whose Open carries the recovered meeting.
        #expect(rig.barNotices.isEmpty)
        #expect(rig.toasts.last?.title == "Recovered 1 meeting.")
        #expect(await rig.choose(.open, on: "meeting.recovered"))
        #expect(rig.opened == [id])

        // A second run (nothing left to recover) says nothing more.
        await recovery.run()
        #expect(announced.count == 1)
        await store.close()
    }

    /// add-always-on: a conversation cut off by a crash gets its words after every waiting meeting, even one that began
    /// later, and is not announced. The meeting's notice does not wait for it.
    @Test func aCutOffConversationIsTranscribedLastAndSilently() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = rig.temporary.store
        let heard = try await first.createHeard(
            startedAt: Date(timeIntervalSinceNow: -600), language: "en", textExpiresAt: nil)
        try await first.beginMeetingJournal(
            id: heard, track: .me, startOffsetMs: 0, createdAt: Date(), audioExpiresAt: nil)
        try await first.appendMeetingAudio(id: heard, track: .me, samples: [Float](repeating: 0.1, count: 16_000))
        let (store, meeting) = try await crashedMeeting(rig)
        #expect(try await store.meeting(id: heard)?.state == .processing)
        #expect(await store.lastMeetingRecoveryBatch == MeetingRecoveryBatch(count: 1, newestID: meeting))

        let postPass = MeetingPostPass(store: store, speech: rig.speech)
        var ended: [String] = []
        postPass.onFinished = { id, written in ended.append(written ? id : "failed") }
        var announced: [(count: Int, after: [String])] = []
        let recovery = MeetingRecovery(store: store, postPass: postPass) { count, _ in
            announced.append((count, ended))
        }
        await recovery.run()

        #expect(ended == [meeting, heard])
        #expect(announced.map(\.count) == [1] && announced.first?.after == [meeting])
        #expect(try await store.meeting(id: heard)?.state == .done)
        let segments = try await store.meetingSegments(id: heard)
        #expect(segments.map(\.text) == ["final me"] && segments.allSatisfy { $0.taint == .mixed })
        await store.close()
    }

    @Test func onlyConversationsWaitingSayNothing() async throws {
        let rig = try await MeetingRig()
        defer { rig.remove() }
        let first = rig.temporary.store
        let heard = try await first.createHeard(startedAt: Date(), language: "en", textExpiresAt: nil)
        await first.close()
        let store = try await rig.temporary.reopened()
        var announced = 0
        let recovery = MeetingRecovery(
            store: store, postPass: MeetingPostPass(store: store, speech: rig.speech)
        ) { _, _ in announced += 1 }
        await recovery.run()
        #expect(try await store.meeting(id: heard)?.state == .done)
        #expect(announced == 0)
        await store.close()
    }
}
