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
    /// Swift's `==` treats canonically equivalent strings as equal, so stored names compare by scalars.
    private func scalars(_ text: String?) -> [UInt32]? { text.map { $0.unicodeScalars.map(\.value) } }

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
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
        // Nothing that draws, and nothing at all.
        for text in [
            "\u{2060}", "\u{202E}\u{202C}", "\u{200D}\u{200C}", "\u{E0041}", "\u{FE0F}\u{200D}", "\u{0301}", "\u{FFFC}",
        ] {
            #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
        }
        #expect(MeetingSpeakerNames.typedName(" \n ") == MeetingSpeakerNames.TypedName.none)
        #expect(MeetingSpeakerNames.typedName("") == MeetingSpeakerNames.TypedName.none)
        #expect(MeetingSpeakerNames.typedName("\u{3000}\u{00A0}\u{2029}") == MeetingSpeakerNames.TypedName.none)
        // A zero-width space is not White_Space: alone it draws nothing, so the sheet says why and keeps the name.
        #expect(MeetingSpeakerNames.typedName("\u{200B}") == .invisible)
        #expect(MeetingSpeakerNames.typedName(" \u{200B}\u{FEFF} ") == .invisible)
        // What draws as a blank is a space, what draws nothing is gone, and the letters are kept as typed.
        #expect(MeetingSpeakerNames.storedName("Jon\u{3164}Rivera\u{2800}") == "Jon Rivera")
        #expect(MeetingSpeakerNames.storedName("Jo\u{034F}n\u{115F}") == "Jon")
        #expect(MeetingSpeakerNames.storedName("Ana\u{FE0F}") == "Ana")
        #expect(MeetingSpeakerNames.storedName("Jon\u{200D}") == "Jon")
        #expect(MeetingSpeakerNames.storedName("Jon\u{E0041}\u{E0042}") == "Jon")
        #expect(scalars(MeetingSpeakerNames.storedName("Jose\u{0301}")) == scalars("Jose\u{0301}"))
        #expect(scalars(MeetingSpeakerNames.storedName("Jos\u{00E9}")) == scalars("Jos\u{00E9}"))
        #expect(MeetingSpeakerNames.typedName(" Me\u{3000}") == .label("Me"))
    }

    /// Round 4: what the rule keeps and what it removes, scalar by scalar.
    @Test func directionMarksAndClosedIsolatesStay() {
        for name in [
            "\u{200F}\u{05D3}\u{05D5}\u{05D3} 2", "Jon \u{200E}(\u{05D3}\u{05D5}\u{05D3})",
            "\u{061C}\u{0639}\u{0644}\u{064A} 3",
            "\u{2068}\u{05D3}\u{05D5}\u{05D3}\u{2069} Jon", "\u{2067}\u{05D3}\u{2066}A\u{2069}\u{2069}",
        ] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
        // An isolate without its PDI, a PDI without an isolate, and embeddings and overrides go.
        #expect(scalars(MeetingSpeakerNames.storedName("\u{2067}Jon")) == scalars("Jon"))
        #expect(scalars(MeetingSpeakerNames.storedName("Jon\u{2069}")) == scalars("Jon"))
        #expect(
            scalars(MeetingSpeakerNames.storedName("\u{2068}\u{05D3}\u{2068}B\u{2069}"))
                == scalars("\u{05D3}\u{2068}B\u{2069}"))
        #expect(scalars(MeetingSpeakerNames.storedName("\u{202E}Jon\u{202C}")) == scalars("Jon"))
        // They never hide a label, and alone they draw nothing.
        for text in [
            "\u{200F}Me", "M\u{200E}e", "\u{2068}Others\u{2069}", "Speaker \u{200F} 2", "\u{061C} In the room",
        ] {
            guard case .label = MeetingSpeakerNames.typedName(text) else {
                Issue.record("not a label: \(text.unicodeScalars.map(\.value))")
                continue
            }
        }
        #expect(MeetingSpeakerNames.typedName("\u{200E}\u{2066}\u{2069}") == .invisible)

        // Where a label is drawn in a line it sits inside FSI ... PDI.
        #expect(
            scalars(MeetingSpeakerNames.isolated("\u{05D3}\u{05D5}\u{05D3} 2"))
                == scalars("\u{2068}\u{05D3}\u{05D5}\u{05D3} 2\u{2069}"))
    }

    @Test func onlyAWellFormedTagFlagKeepsItsTags() {
        let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        let seven = "\u{1F3F4}\u{E0061}\u{E0062}\u{E0063}\u{E0064}\u{E0065}\u{E0066}\u{E0031}\u{E007F}"
        #expect(scalars(MeetingSpeakerNames.storedName("\(scotland) Ewan")) == scalars("\(scotland) Ewan"))
        #expect(scalars(MeetingSpeakerNames.storedName(seven)) == scalars(seven))
        // Eight tags, no cancel tag, a capital tag letter, a tag space, or tags with no flag: only the flag stays.
        for tags in [
            "\u{E0061}\u{E0062}\u{E0063}\u{E0064}\u{E0065}\u{E0066}\u{E0067}\u{E0068}\u{E007F}",
            "\u{E0067}\u{E0062}", "\u{E0047}\u{E0042}\u{E007F}", "\u{E0067}\u{E0020}\u{E0062}\u{E007F}", "\u{E007F}",
        ] {
            #expect(scalars(MeetingSpeakerNames.storedName("\u{1F3F4}\(tags)")) == scalars("\u{1F3F4}"))
        }
        #expect(scalars(MeetingSpeakerNames.storedName("Jon\u{E0067}\u{E0062}\u{E007F}")) == scalars("Jon"))
        #expect(scalars(MeetingSpeakerNames.storedName("\(scotland)\u{E0068}\u{E0069}")) == scalars(scotland))
    }

    @Test func privateUseAndUnassignedDraw() {
        for name in ["\u{F8FF}", "\u{F8FF} Jon", "Jon\u{0378}", "Jon\u{1FAFF}", "x\u{EFFFD}"] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
        // Notes chore: alone, a private-use or unassigned character may draw nothing, so only the Apple logo is a name.
        for text in [
            "\u{F850}", "\u{F870}\u{F871}", "\u{0E00}", "\u{0378}", "\u{EFFFD}", "\u{E000} \u{FB0F}",
            "\u{FFFC}\u{F850}",
        ] {
            #expect(MeetingSpeakerNames.typedName(text) == .invisible, "\(text.unicodeScalars.map(\.value))")
        }
        // Unassigned default-ignorable code points stay out: they are reserved to draw nothing.
        #expect(MeetingSpeakerNames.typedName("\u{FFF0}\u{2065}\u{E0FFF}") == .invisible)
    }

    /// Round 5: a typed space separator stays as typed; tabs and line breaks become a space; runs keep their first.
    @Test func typedSpacesStay() {
        for name in ["\u{5C71}\u{7530}\u{3000}\u{592A}\u{90CE}", "Jean\u{00A0}Pierre", "Jon\u{202F}Rivera"] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
        for (typed, stored) in [
            ("\u{5C71}\u{7530}\u{3000}\u{3000}\u{592A}\u{90CE}", "\u{5C71}\u{7530}\u{3000}\u{592A}\u{90CE}"),
            ("\u{5C71}\u{7530} \u{3000}\u{592A}\u{90CE}", "\u{5C71}\u{7530} \u{592A}\u{90CE}"),
            ("Jon\t\nRivera", "Jon Rivera"), ("\u{3000}Jon\u{00A0}", "Jon"), ("Jon\u{2028}Rivera", "Jon Rivera"),
        ] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(typed)) == scalars(stored),
                "\(typed.unicodeScalars.map(\.value))")
        }
        // Any space separator between the words of a label still reads as the label.
        for text in ["Speaker\u{3000}2", "in\u{3000}\u{3000}the room", "In\u{00A0}the\u{2003}room"] {
            guard case .label = MeetingSpeakerNames.typedName(text) else {
                Issue.record("not a label: \(text.unicodeScalars.map(\.value))")
                continue
            }
        }
    }

    /// The notes chore: a run of gaps keeps its first typed space separator, so a tab before U+3000 gives way to it;
    /// a direction mark or isolate does not split a run, and a run at either end goes inside an isolate too.
    @Test func aRunKeepsItsFirstTypedSpaceAcrossMarks() {
        for (typed, stored) in [
            ("Jon\t\u{3000}Rivera", "Jon\u{3000}Rivera"), ("Jon \u{3000}Rivera", "Jon Rivera"),
            ("Jon\u{2800}\u{00A0}Rivera", "Jon\u{00A0}Rivera"), ("Jon\t\nRivera", "Jon Rivera"),
            ("\u{05D0} \u{200F} Jon", "\u{05D0} \u{200F}Jon"),
            ("\u{2068} \u{05D3}\u{05D5}\u{05D3} \u{2069}", "\u{2068}\u{05D3}\u{05D5}\u{05D3}\u{2069}"),
            ("\u{05D0}\u{200F} ", "\u{05D0}\u{200F}"), ("\u{200F} \u{05D0}", "\u{200F}\u{05D0}"),
            ("\u{05D0}\u{2067}\t\u{3000}B\u{2069}", "\u{05D0}\u{3000}\u{2067}B\u{2069}"),
        ] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(typed)) == scalars(stored),
                "\(typed.unicodeScalars.map(\.value))")
        }
    }

    /// Notes chore audit 1: a run's space beside an isolate's edge sits outside it, so the words around the isolate
    /// keep their space ("Jon ⁨דוד⁩ Ana", not "Jon  דודAna").
    @Test func aRunsSpaceSitsOutsideAnIsolate() {
        let david = "\u{05D3}\u{05D5}\u{05D3}"
        for (typed, stored) in [
            ("Jon \u{2068} \(david) \u{2069} Ana", "Jon \u{2068}\(david)\u{2069} Ana"),
            ("\u{2068}\(david) \u{2069} Ana", "\u{2068}\(david)\u{2069} Ana"),
            ("Jon\u{2068} \(david)\u{2069}", "Jon \u{2068}\(david)\u{2069}"),
            ("\(david)\u{2068}\u{2067} Jon\u{2069}\u{2069}", "\(david) \u{2068}\u{2067}Jon\u{2069}\u{2069}"),
            ("\(david) \u{200F}\u{2069}\u{2068}x\u{2069}", "\(david) \u{200F}\u{2068}x\u{2069}"),
            ("Jon \u{200F} \(david)", "Jon \u{200F}\(david)"),
        ] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(typed)) == scalars(stored),
                "\(typed.unicodeScalars.map(\.value))")
        }
    }

    /// Notes chore audit 2: saving a stored name again keeps it as it is, empty isolates and spaces beside them
    /// included ("⁦Others⁨⁩⁩ \u{F850}" kept its space outside the isolates).
    @Test func aSecondSaveKeepsTheName() {
        let alphabet: [Unicode.Scalar] = [
            "a", "M", "e", "2", " ", "\t", "\u{00A0}", "\u{3000}", "\u{05D3}", "\u{0662}", "\u{07C2}", "\u{200E}",
            "\u{200F}", "\u{061C}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200D}", "\u{FE0F}",
            "\u{F850}", "\u{F8FF}", "\u{0E00}", "\u{FFFC}", "\u{1680}", "\u{200B}", "\u{1F3F4}", "\u{E0067}",
            "\u{E007F}",
        ]
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let fixed = [
            "\u{2066}Others\u{2068}\u{2069}\u{2069}\t\u{F850}\u{05D3}\u{05D5}\u{05D3}",
            "\u{05D3}\u{05D5}\u{05D3}\u{2066}\u{2067}\u{00A0}\u{2069}\u{05D3}\u{05D5}\u{05D3}2\u{2069}",
        ]
        let random = (0..<20_000).map { _ in
            String(String.UnicodeScalarView((0..<(1 + next(10))).map { _ in alphabet[next(alphabet.count)] }))
        }
        var unstable: [[UInt32]] = []
        for text in fixed + random {
            guard let once = MeetingSpeakerNames.storedName(text) else { continue }
            if scalars(MeetingSpeakerNames.storedName(once)) != scalars(once) { unstable.append(scalars(text) ?? []) }
        }
        #expect(unstable.isEmpty, "\(unstable.count) change on a second save, first \(unstable.prefix(3))")
        // The first save keeps the space outside the isolates it sits beside.
        #expect(
            scalars(MeetingSpeakerNames.storedName(fixed[0]))
                == scalars("\u{2066}Others\u{2068}\u{2069}\u{2069} \u{F850}\u{05D3}\u{05D5}\u{05D3}"))
    }

    /// Notes chore audit 1 (B1): a private-use or unassigned character, the object replacement character or the null
    /// notehead can draw nothing inside a name, so the label check reads the name without them ("Me\u{F850}" draws
    /// "Me"); a name of only such characters, or with other letters, stays as typed.
    @Test func charactersThatMayDrawNothingDoNotHideALabel() {
        for text in [
            "Speaker\u{F850}2", "Speaker \u{F870}2", "Speaker 2\u{FB0F}", "Speaker\u{FFFC}2", "Me\u{F850}",
            "Me\u{0E00}",
            "Others\u{0E00}", "Others\u{181A}", "In the\u{A48D} room", "\u{1D159}Me", "Me\u{F8FF}",
            // Audit 2: a space left beside a dropped character is no part of the label.
            "Me \u{F850}", "Others\u{3000}\u{F850}", "Speaker 2 \u{FB0F}", "\u{F850} Me", "Speaker \u{F850} 2",
            "Me\t\u{F850}", "Me\u{00A0}\u{FB0F}", "In the room \u{FFFC}",
        ] {
            guard case .label = MeetingSpeakerNames.typedName(text) else {
                Issue.record("not a label: \(text.unicodeScalars.map(\.value))")
                continue
            }
        }
        for name in ["\u{F8FF}", "Jon\u{F850}", "\u{E000} Speaker", "Jon\u{0E00}Rivera"] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
    }

    /// The notes chore (N7): the base of a joiner or selector is the last character before it other than a mark, so
    /// one after a space and a mark has nothing to join.
    @Test func aModifierAfterASpaceAndAMarkGoes() {
        #expect(scalars(MeetingSpeakerNames.storedName("Jon \u{200F}\u{FE0F}Rivera")) == scalars("Jon Rivera"))
        #expect(
            scalars(MeetingSpeakerNames.storedName("\u{05D0} \u{200F}\u{200D}\u{05D1}"))
                == scalars("\u{05D0} \u{200F}\u{05D1}"))
    }

    /// The notes chore: the Ogham space mark draws a stroke, so it is a character of the name, not a space.
    @Test func theOghamSpaceMarkIsACharacter() {
        for name in ["Speaker\u{1680}2", "\u{1680}Me", "Jon\u{1680}"] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(name)) == scalars(name), "\(name.unicodeScalars.map(\.value))")
        }
        #expect(MeetingSpeakerNames.typedName("\u{1680}") == .none)
    }

    /// Round 6: a name with no right-to-left letter keeps no direction mark or isolate, so no mark can reorder it into
    /// a label.
    @Test func aNameWithoutARightToLeftLetterKeepsNoMarks() {
        for (typed, stored) in [
            ("\u{200F}2 Speaker", "2 Speaker"), ("\u{2067}2 Speaker\u{2069}", "2 Speaker"),
            ("2\u{200F}Speaker", "2Speaker"),
            ("\u{200F}e\u{200F}M", "eM"), ("Jon\u{200E} Rivera", "Jon Rivera"),
            ("\u{2066}a\u{2067}b\u{2069}c\u{2069}", "abc"),
            ("\u{2068}\u{1F1EF}\u{1F1F5}\u{2069}", "\u{1F1EF}\u{1F1F5}"),
            ("\u{200F}\u{0662} Jon", "\u{0662} Jon"),
        ] {
            #expect(
                scalars(MeetingSpeakerNames.storedName(typed)) == scalars(stored),
                "\(typed.unicodeScalars.map(\.value))")
        }
        // A label written between marks is still the label.
        for text in ["\u{200F}Speaker 2\u{200F}", "\u{2067}others\u{2069}", "M\u{200F}e", "\u{061C}In the room"] {
            guard case .label = MeetingSpeakerNames.typedName(text) else {
                Issue.record("not a label: \(text.unicodeScalars.map(\.value))")
                continue
            }
        }
        // A right-to-left letter keeps the marks: it draws itself, so the name cannot draw as a label.
        let hebrew = "\u{200F}\u{05D3}\u{05D5}\u{05D3} 2"
        #expect(scalars(MeetingSpeakerNames.storedName(hebrew)) == scalars(hebrew))
    }

    /// Round 6 (S10): a joiner or selector after a typed space separator has nothing to join, so it goes.
    @Test func aModifierAfterATypedSpaceGoes() {
        #expect(scalars(MeetingSpeakerNames.storedName("Jon\u{3000}\u{200D}Rivera")) == scalars("Jon\u{3000}Rivera"))
        #expect(scalars(MeetingSpeakerNames.storedName("Jon\u{00A0}\u{FE0F}Rivera")) == scalars("Jon\u{00A0}Rivera"))
        #expect(MeetingSpeakerNames.typedName("Me\u{3000}\u{FE0F}") == .label("Me"))
    }

    /// The Khitan filler draws a blank (C2), like the braille blank and the Hangul fillers.
    @Test func theKhitanFillerIsASpace() {
        #expect(scalars(MeetingSpeakerNames.storedName("Jon\u{16FE4}Rivera")) == scalars("Jon Rivera"))
        #expect(MeetingSpeakerNames.typedName("Me\u{16FE4}") == .label("Me"))
        #expect(MeetingSpeakerNames.typedName("\u{16FE4}") == .invisible)
    }

    @Test func hostileNamesPassThroughAsText() {
        let name = "Jon\u{202E} <b>\n"
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1, name: name)]
        #expect(label("a", speakers).text == name)
    }
}
