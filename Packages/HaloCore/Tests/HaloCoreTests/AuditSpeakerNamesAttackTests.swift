import Foundation
import Testing

@testable import HaloCore

/// Independent audit attacks on speaker labels and the speech contract (add-meeting-speakers slice 1).
@Suite struct AuditSpeakerNamesAttackTests {
    typealias Speaker = MeetingSpeakerNames.Speaker

    private func label(_ id: String?, _ speakers: [Speaker], track: MeetingTrack = .others, inPerson: Bool = false)
        -> MeetingSpeakerNames.Label
    {
        MeetingSpeakerNames.label(speakerID: id, track: track, speakers: speakers, callLabel: nil, inPerson: inPerson)
    }

    @Test func aThreeWayLoopShowsEachSpeakerItself() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, name: "Jon", mergedInto: "b"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "c"),
            Speaker(id: "c", track: .others, ordinal: 3, name: "Cameron", mergedInto: "a"),
        ]
        #expect(label("a", speakers) == .init(text: "Jon", speakerID: "a"))
        #expect(label("b", speakers) == .init(text: "Speaker 2", speakerID: "b"))
        #expect(label("c", speakers) == .init(text: "Cameron", speakerID: "c"))
        #expect(MeetingSpeakerNames.listed(speakers, track: .others).map(\.id) == ["a", "b", "c"])
    }

    @Test func aLoopBehindAChainEnds() {
        // d -> a -> b -> a: d's line ends in the loop; the loop is ignored, so d shows itself.
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, mergedInto: "b"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "a"),
            Speaker(id: "d", track: .others, ordinal: 4, name: "Jon", mergedInto: "a"),
        ]
        #expect(label("d", speakers) == .init(text: "Jon", speakerID: "d"))
    }

    @Test func aJoinAcrossTracksOrToAMissingSpeakerStops() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, mergedInto: "m"),
            Speaker(id: "m", track: .me, ordinal: 1, name: "Jon"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "missing"),
        ]
        #expect(label("a", speakers) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(label("b", speakers) == .init(text: "Speaker 2", speakerID: "b"))
        // A Me line whose speaker id belongs to the other track keeps the track's label.
        #expect(label("a", speakers, track: .me, inPerson: true) == .init(text: "In the room", speakerID: nil))
    }

    @Test func duplicateIdsTakeTheFirst() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"),
            Speaker(id: "a", track: .others, ordinal: 2, name: "Cameron"),
            Speaker(id: "b", track: .others, ordinal: 3),
        ]
        #expect(label("a", speakers).text == "Jon")
    }

    @Test func aBlankPersonNameFallsBackToTheTypedName() {
        let speaker = Speaker(id: "a", track: .others, ordinal: 1, name: "Jon", personName: " \n")
        #expect(MeetingSpeakerNames.name(of: speaker) == "Jon")
        let owner = Speaker(id: "b", track: .me, ordinal: 1, isOwner: true)
        #expect(MeetingSpeakerNames.name(of: owner) == "Me")
    }

    @Test func theContractDecodesHostileSpeakerFields() throws {
        let json = Data(
            """
            {"segments":[{"startMilliseconds":0,"endMilliseconds":10,"text":"a","gated":false,"speaker":-3},
              {"startMilliseconds":10,"endMilliseconds":20,"text":"b","gated":false}],
             "engine":"ultra","audioMilliseconds":20,"decodeMilliseconds":1,"echoNotRemoved":false,
             "speakers":[]}
            """.utf8)
        let transcript = try JSONDecoder().decode(MeetingTranscript.self, from: json)
        #expect(transcript.segments.map(\.speaker) == [-3, nil])
        #expect(transcript.speakers == [])
        // No voice summary rides along: the reply's speaker entries carry speech time only.
        let encoded = try JSONEncoder().encode(SeparatedSpeaker(speechMilliseconds: 5))
        let keys = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any]).keys
        #expect(Array(keys) == ["speechMilliseconds"])
    }

    @Test func anOldRequestDecodesWithoutSeparation() throws {
        let request = SpeechSessionRequest(
            sessionID: UUID(), language: .en, kind: .meetingRepass, track: .others, separateSpeakers: true)
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        object.removeValue(forKey: "separateSpeakers")
        let decoded = try JSONDecoder().decode(
            SpeechSessionRequest.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.separateSpeakers == nil)
    }
}
