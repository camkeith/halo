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
        // A renamed call label can no longer be changed once the call has speakers, so it is not shown.
        #expect(label("a", one, call: "Design review") == .init(text: "Others", speakerID: nil))
        #expect(label(nil, [], call: "Design review") == .init(text: "Design review", speakerID: nil))
        let room = [Speaker(id: "m", track: .me, ordinal: 1)]
        #expect(label(nil, room, call: "Design review") == .init(text: "Design review", speakerID: nil))
        #expect(label("a", one, call: " ") == .init(text: "Others", speakerID: nil))
        let named = [Speaker(id: "a", track: .others, ordinal: 1, name: "Cameron")]
        #expect(label("a", named) == .init(text: "Cameron", speakerID: "a"))
    }

    @Test func aLineWithoutASpeakerKeepsTheTracksLabel() {
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2)]
        #expect(label(nil, speakers) == .init(text: "Others", speakerID: nil))
        #expect(label("gone", speakers) == .init(text: "Others", speakerID: nil))
        #expect(label(nil, speakers, call: "Jon") == .init(text: "Others", speakerID: nil))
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

    /// The one rule for stored names (sheet and store, D9): a name is refused only when it is exactly one of the
    /// transcript's labels, in compatibility form and without case. Accents and other scripts are never folded, since
    /// only the owner names their speakers and a lookalike deceives nobody.
    @Test func onlyTheTranscriptsOwnLabelsAreRefused() {
        for text in [
            "Me", "ME", "me", "\u{1D40C}\u{1D41E}", "\u{FF2D}\u{FF45}", "\u{24C2}e", "Others", "OTHERS", "In the room",
            "in  the\nroom", "Speaker 3", "SPEAKER 12", "Speaker \u{0663}", "Speaker \u{FF12}", "M\u{FE0F}e",
            "M\u{034F}e", "\u{FE0F} Me", "Me \u{200D}", "Speaker\u{2800}2", "speaker2",
        ] {
            guard case .label = MeetingSpeakerNames.typedName(text) else {
                Issue.record("not a label: \(text.unicodeScalars.map(\.value))")
                continue
            }
            #expect(MeetingSpeakerNames.storedName(text) == nil, "\(text.unicodeScalars.map(\.value))")
        }
        for name in [
            "M\u{1EB9}", "M\u{1EC7}", "M\u{1EC5}", "M\u{00E9}", "Oth\u{00E9}rs", "\u{041C}\u{0435}", "\u{039C}\u{03B5}",
            "M\u{0435}", "\u{13B7}\u{13AC}", "\u{0555}thers", "\u{1D0D}\u{1D07}", "\u{0405}peaker 3",
            "Speaker Two", "Мария", "Μαρία", "Mel", "Meg", "Others team", "Speaker Jon", "Speaker", "Jon (Me)", "قمر",
            "\u{03BC}\u{03B5}", "\u{2764}\u{FE0F} Ana", "Ana \u{2764}\u{FE0F}", "\u{1820}\u{180B}\u{1821}",
            "\u{FF2A}on", "\u{3131}\u{314F}",
        ] {
            #expect(MeetingSpeakerNames.storedName(name) == name, "\(name.unicodeScalars.map(\.value))")
        }
        // Nothing that draws, and nothing at all.
        for text in [
            "\u{2060}", "\u{202E}\u{202C}", "\u{200D}\u{200C}", "\u{E0041}", "\u{FE0F}\u{200D}", "\u{0301}", "\u{FFFC}",
        ] {
            #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
        }
        #expect(MeetingSpeakerNames.typedName(" \n ") == MeetingSpeakerNames.TypedName.none)
        #expect(MeetingSpeakerNames.typedName("") == MeetingSpeakerNames.TypedName.none)
        // What draws as a blank is a space, what draws nothing is gone, and the letters are kept as typed.
        #expect(MeetingSpeakerNames.storedName("Jon\u{3164}Rivera\u{2800}") == "Jon Rivera")
        #expect(MeetingSpeakerNames.storedName("Jo\u{034F}n\u{115F}") == "Jon")
        #expect(MeetingSpeakerNames.storedName("Ana\u{FE0F}") == "Ana")
        #expect(MeetingSpeakerNames.storedName("Jon\u{200D}") == "Jon")
        #expect(MeetingSpeakerNames.storedName("Jon\u{E0041}\u{E0042}") == "Jon")
        #expect(MeetingSpeakerNames.storedName("Jose\u{0301}") == "Jos\u{00E9}")
        #expect(MeetingSpeakerNames.typedName(" Me\u{3000}") == .label("Me"))
    }

    @Test func hostileNamesPassThroughAsText() {
        let name = "Jon\u{202E} <b>\n"
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1, name: name)]
        #expect(label("a", speakers).text == name)
    }
}
