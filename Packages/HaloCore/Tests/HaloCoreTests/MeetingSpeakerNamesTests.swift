import Testing

@testable import HaloCore

/// Transcript labels for separated speakers (add-meeting-speakers task 1.10).
@Suite struct MeetingSpeakerNamesTests {
    typealias Speaker = MeetingSpeakerNames.Speaker

    private func label(
        _ id: String?, _ speakers: [Speaker], track: MeetingTrack = .others, call: String? = nil,
        inPerson: Bool = false
    ) -> MeetingSpeakerNames.Label {
        MeetingSpeakerNames.label(
            speakerID: id, track: track, speakers: speakers, callLabel: call, inPerson: inPerson)
    }

    @Test func unnamedSpeakersAreNumberedAndNamedOnesShowTheirName() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2, name: "Jon"),
            Speaker(id: "c", track: .others, ordinal: 3, name: "  "),
        ]
        #expect(label("a", speakers) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(label("b", speakers) == .init(text: "Jon", speakerID: "b"))
        #expect(label("c", speakers) == .init(text: "Speaker 3", speakerID: "c"))
    }

    @Test func oneUnnamedSpeakerKeepsTheTracksLabel() {
        let one = [Speaker(id: "a", track: .others, ordinal: 1)]
        #expect(label("a", one) == .init(text: "Others", speakerID: nil))
        #expect(label("a", one, call: "Design review") == .init(text: "Design review", speakerID: nil))
        #expect(label("a", one, call: " ") == .init(text: "Others", speakerID: nil))
        let named = [Speaker(id: "a", track: .others, ordinal: 1, name: "Cameron")]
        #expect(label("a", named) == .init(text: "Cameron", speakerID: "a"))
    }

    @Test func aLineWithoutASpeakerKeepsTheTracksLabel() {
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2)]
        #expect(label(nil, speakers) == .init(text: "Others", speakerID: nil))
        #expect(label("gone", speakers) == .init(text: "Others", speakerID: nil))
        #expect(label(nil, speakers, track: .me, inPerson: true) == .init(text: "In the room", speakerID: nil))
    }

    @Test func meLinesReadMeUnlessInPerson() {
        let room = [Speaker(id: "a", track: .me, ordinal: 1), Speaker(id: "b", track: .me, ordinal: 2, name: "Jon")]
        #expect(label("b", room, track: .me) == .init(text: "Me", speakerID: nil))
        #expect(label("b", room, track: .me, inPerson: true) == .init(text: "Jon", speakerID: "b"))
        #expect(label("a", room, track: .me, inPerson: true) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(label("a", [room[0]], track: .me, inPerson: true) == .init(text: "In the room", speakerID: nil))
    }

    @Test func aJoinedSpeakerShowsItsTarget() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "a"),
            Speaker(id: "c", track: .others, ordinal: 3),
        ]
        #expect(label("b", speakers) == .init(text: "Jon", speakerID: "a"))
        // Joined together, two unnamed speakers are one: the track's label.
        let pair = [
            Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "a"),
        ]
        #expect(label("b", pair) == .init(text: "Others", speakerID: nil))
    }

    @Test func aLoopingOrForeignJoinStops() {
        let loop = [
            Speaker(id: "a", track: .others, ordinal: 1, mergedInto: "b"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "a"),
            Speaker(id: "c", track: .others, ordinal: 3),
        ]
        #expect(label("a", loop) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(label("b", loop) == .init(text: "Speaker 2", speakerID: "b"))
        #expect(MeetingSpeakerNames.listed(loop, track: .others).map(\.id) == ["a", "b", "c"])
        let foreign = [
            Speaker(id: "a", track: .others, ordinal: 1, mergedInto: "m"), Speaker(id: "m", track: .me, ordinal: 1),
            Speaker(id: "c", track: .others, ordinal: 2),
        ]
        #expect(label("a", foreign) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(label("m", foreign, track: .others) == .init(text: "Others", speakerID: nil))
    }

    @Test func resolveAndListedFollowJoins() {
        let speakers = [
            Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "c"),
            Speaker(id: "c", track: .others, ordinal: 3, mergedInto: "a"), Speaker(id: "m", track: .me, ordinal: 1),
        ]
        #expect(MeetingSpeakerNames.resolve("b", in: speakers)?.id == "a")
        #expect(MeetingSpeakerNames.resolve("x", in: speakers) == nil)
        #expect(MeetingSpeakerNames.listed(speakers, track: .others).map(\.id) == ["a"])
        #expect(MeetingSpeakerNames.listed(speakers, track: .me).map(\.id) == ["m"])
    }

    @Test func aPersonOrTheOwnerNamesBeforeATypedName() {
        let speakers = [
            Speaker(id: "a", track: .me, ordinal: 1, name: "typed", personName: "Jon Rivera"),
            Speaker(id: "b", track: .me, ordinal: 2, isOwner: true),
        ]
        #expect(label("a", speakers, track: .me, inPerson: true).text == "Jon Rivera")
        #expect(label("b", speakers, track: .me, inPerson: true).text == "Me")
    }

    @Test func selfJoinsLassoLoopsAndLongChainsStayBounded() {
        let odd = [
            Speaker(id: "a", track: .others, ordinal: 1, mergedInto: "a"),
            Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "c"),
            Speaker(id: "c", track: .others, ordinal: 3, mergedInto: "d"),
            Speaker(id: "d", track: .others, ordinal: 4, mergedInto: "c"),
        ]
        #expect(label("a", odd) == .init(text: "Speaker 1", speakerID: "a"))
        #expect(MeetingSpeakerNames.resolve("b", in: odd)?.id == "b")
        #expect(MeetingSpeakerNames.listed(odd, track: .others).map(\.ordinal) == [1, 2, 3, 4])
        let chain = (0..<500).map { index in
            Speaker(
                id: "s\(index)", track: .others, ordinal: index + 1, name: index == 499 ? "Cameron" : nil,
                mergedInto: index == 499 ? nil : "s\(index + 1)")
        }
        #expect(label("s0", chain) == .init(text: "Cameron", speakerID: "s499"))
        #expect(MeetingSpeakerNames.listed(chain, track: .others).map(\.id) == ["s499"])
        #expect(label("s0", []) == .init(text: "Others", speakerID: nil))
    }

    @Test func hostileNamesPassThroughAsText() {
        let name = "Jon\u{202E} <b>\n"
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1, name: name)]
        #expect(label("a", speakers).text == name)
    }
}
