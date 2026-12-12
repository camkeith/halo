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
        await rig.coordinator.perform(.open)
        #expect(rig.opened == [id])

        // A second run (nothing left to recover) says nothing more.
        await recovery.run()
        #expect(announced.count == 1)
        await store.close()
    }
}
