import Foundation
import GRDB
import HaloCore
import Testing

@testable import HaloData

@Suite struct GraphMeetingMentionTests {
    @Test func originalBlockReplaysAndSurvivesOnlyIndependentTrackChanges() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start)
        let meeting = try await startMeeting(store, at: start, title: "José Li")
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 500, endMs: 750, text: "🚀 José Li")],
            engine: "test", ms: 1)
        #expect(try await store.snapshotGraphMeetingMentions(id: meeting) == nil)
        try await store.setMeetingState(id: meeting, .done)
        let snapshot = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        let block = snapshot.blockID
        #expect(snapshot.text == "🚀 José Li")
        #expect(try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: block) == nil)
        let matches = [GraphNoteMentionMatch(personID: owner.identity.id, range: 3..<10)]
        try await store.publishGraphMeetingMentions(snapshot, matches: matches)
        let replay = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: block, offset: 3))
        try await store.publishGraphMeetingMentions(replay, matches: matches)
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let query = GraphNeighborQuery(
            nodeID: owner.identity.id, scope: scope, time: .during(nil), includeMentions: true)
        let rows = try await store.graphTimeline(query).rows
        #expect(rows.count == 1)
        let evidence = try #require(rows.first?.evidenceID)
        let proof = try #require(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)))
        #expect(proof.taint == .mixed)
        #expect(proof.source == .meeting(id: meeting, revision: snapshot.revision, block: block, range: 3..<10))
        #expect(proof.time == .interval(start: start.addingTimeInterval(0.5), end: start.addingTimeInterval(0.75)))
        let restricted = GraphEvidenceScope(notes: .all, meetings: .all)
        #expect(try await store.graphEvidence(id: evidence, scope: restricted, time: .during(nil)) == nil)
        try await store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 0, endMs: 100, text: "Hi")],
            engine: "test", ms: 1)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphMeetingMentions(replay, matches: matches)
        }
        let current = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: block, offset: 3))
        #expect(current.revision != snapshot.revision)
        try await store.publishGraphMeetingMentions(current, matches: matches)
        #expect(try await store.graphTimeline(query).rows.first?.evidenceID == evidence)
        try await store.replaceSegments(
            meetingID: meeting, track: .others, with: [.init(startMs: 500, endMs: 750, text: "🚀 José Li!")],
            engine: "test", ms: 1)
        #expect(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)) == nil)
        let segments = try await store.meetingSegments(id: meeting)
        let replacement = try #require(segments.first { $0.track == .others })
        let fresh = try #require(
            try await store.snapshotGraphMeetingMentions(id: meeting, afterBlock: replacement.id, offset: 3))
        try await store.publishGraphMeetingMentions(fresh, matches: matches)
        try await store.redactMeetingSegment(meetingID: meeting, segmentID: replacement.id)
        await #expect(throws: StoreError.conflict) {
            try await store.publishGraphMeetingMentions(fresh, matches: matches)
        }
        let count = try await store.withDatabase { db in try Int.fetchOne(db, sql: "SELECT count(*) FROM mention") }
        #expect(count == 0)
    }

    @Test func changedProvenanceProducesOneCurrentProof() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "Sam Li", at: start)
        let meeting = try await startMeeting(store, at: start, title: "Plan")
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 0, endMs: 750, text: "Sam Li")],
            engine: "test", ms: 1)
        let matches = [GraphNoteMentionMatch(personID: owner.identity.id, range: 0..<6)]
        let snapshot = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        try await store.publishGraphMeetingMentions(snapshot, matches: matches)
        _ = try await store.setInPerson(id: meeting, true, at: start.addingTimeInterval(2))
        let current = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        try await store.publishGraphMeetingMentions(current, matches: matches)
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let query = GraphNeighborQuery(
            nodeID: owner.identity.id, scope: scope, time: .during(nil), includeMentions: true)
        let rows = try await store.graphTimeline(query).rows
        #expect(rows.count == 1)
        let evidence = try #require(rows.first?.evidenceID)
        let proof = try #require(try await store.graphEvidence(id: evidence, scope: scope, time: .during(nil)))
        #expect(proof.taint == .mixed)
    }

    @Test func publishedMeetingMentionFollowsRenameAndUndo() async throws {
        let fixture = StoreFixture()
        defer { fixture.remove() }
        let store = fixture.store()
        try await store.open()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = try await store.createGraphIdentity(kind: .person, displayName: "José Li", at: start).identity
        let meeting = try await startMeeting(store, at: start, title: "Plan")
        try await store.setMeetingState(id: meeting, .done)
        try await store.replaceSegments(
            meetingID: meeting, track: .me, with: [.init(startMs: 0, endMs: 750, text: "Jose Li")],
            engine: "test", ms: 1)
        let snapshot = try #require(try await store.snapshotGraphMeetingMentions(id: meeting))
        try await store.publishGraphMeetingMentions(snapshot, matches: [.init(personID: owner.id, range: 0..<7)])
        let scope = GraphEvidenceScope(notes: .all, meetings: .all, ownerIdentities: true)
        let query = GraphNeighborQuery(nodeID: owner.id, scope: scope, time: .during(nil), includeMentions: true)
        let proof = try #require(try await store.graphTimeline(query).rows.first?.evidenceID)

        let equivalent = try #require(
            try await store.renameGraphIdentity(
                id: owner.id, expectedRevision: owner.revision, to: "JOSE  LI", at: start.addingTimeInterval(2)))
        #expect(try await store.graphEvidence(id: proof, scope: scope, time: .during(nil)) != nil)
        let renamed = try #require(
            try await store.renameGraphIdentity(
                id: owner.id, expectedRevision: equivalent.identity.revision, to: "Sam Li",
                at: start.addingTimeInterval(3)))
        #expect(try await store.graphEvidence(id: proof, scope: scope, time: .during(nil)) == nil)
        let withinBlock: GraphTimeFilter = .asOf(start.addingTimeInterval(0.5))
        #expect(try await store.graphEvidence(id: proof, scope: scope, time: withinBlock) != nil)
        _ = try await store.undoChangeSet(id: renamed.changeSetID, at: start.addingTimeInterval(4))
        #expect(try await store.graphEvidence(id: proof, scope: scope, time: .during(nil)) != nil)
    }
}
