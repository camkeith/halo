import AppKit
import Foundation
import HaloCore
import SwiftUI
import Testing

@testable import HaloUI

/// The Speakers sheet's corrections, the person menu and Spoken By (add-meeting-speakers tasks 2.2 and 2.3).
@Suite struct MeetingSpeakerCorrectionStateTests {
    typealias Speaker = MeetingSpeakerNames.Speaker
    typealias Sheet = MeetingSpeakersSheetState

    static func input(
        _ speakers: [Speaker], _ lines: [(String, String?)], track: MeetingSpeaker = .others, inPerson: Bool = false,
        phase: MeetingPhase = .done, gapAfter: Int? = nil
    ) -> MeetingViewInput {
        MeetingViewInput(
            id: "m1", title: nil, startedAt: Date(timeIntervalSince1970: 1_796_652_120),
            durationMilliseconds: 600_000, language: MeetingLanguageOption(id: "en", name: "English"), phase: phase,
            inPerson: inPerson, speakers: speakers, speakerModel: .downloaded,
            segments: lines.enumerated().map { index, line in
                MeetingSegmentInput(
                    id: line.0, speaker: track, startMilliseconds: index * 60_000,
                    endMilliseconds: index * 60_000 + 60_000, text: "words", isFinal: true, speakerID: line.1)
            },
            gaps: gapAfter.map {
                [
                    MeetingGapInput(
                        speaker: nil, startMilliseconds: $0 * 60_000 + 59_000, endMilliseconds: $0 * 60_000 + 60_000,
                        reason: .paused)
                ]
            } ?? [], timeZone: .gmt, locale: Locale(identifier: "en_US"))
    }

    private func rows(_ sheet: Sheet) -> [Sheet.Row] {
        if case .speakers(let rows) = sheet.content { rows } else { [] }
    }

    @Test func aRowCarriesItsPersonItsJoinsAndWhoElseIsThere() throws {
        let sheet = Sheet.make(
            Self.input(
                [
                    Speaker(id: "a", track: .others, ordinal: 1, personName: "Jon", personID: "entity:1"),
                    Speaker(id: "b", track: .others, ordinal: 2, name: "Cameron"),
                    Speaker(id: "c", track: .others, ordinal: 3, mergedInto: "a"),
                ], [("1", "a"), ("2", "b"), ("3", "c"), ("4", "c")]))
        let found = rows(sheet)
        #expect(found.map(\.id) == ["a", "b"])
        #expect(found[0].person == .init(id: "entity:1", name: "Jon"))
        #expect(found[0].openPersonLabel == "Open \u{2068}Jon\u{2069}")
        #expect(found[0].timeSpoken == "3 minutes", "a joined speaker's lines count for the one they show")
        #expect(found[0].joined == [.init(id: "c", label: "Speaker 3", timeSpoken: "2 minutes")])
        #expect(found[0].joins == [.init(id: "b", label: "Cameron")])
        #expect(found[1].person == nil && found[1].joined.isEmpty && found[1].joins == [.init(id: "a", label: "Jon")])
        #expect(found.allSatisfy { !$0.offersMe && !$0.isMe })
    }

    @Test func meIsOfferedInTheRoomOnly() {
        let room = rows(
            Sheet.make(
                Self.input(
                    [
                        Speaker(id: "a", track: .me, ordinal: 1, isOwner: true),
                        Speaker(id: "b", track: .me, ordinal: 2),
                    ],
                    [("1", "a"), ("2", "b")], track: .me, inPerson: true)))
        #expect(room.map(\.offersMe) == [true, true])
        #expect(room.map(\.isMe) == [true, false])
        #expect(room.map(\.name) == ["Me", ""] && room.map(\.isEditable) == [false, true])
        #expect(room[1].joins.map(\.label) == ["Me"])
        let call = rows(Sheet.make(Self.input([Speaker(id: "a", track: .others, ordinal: 1)], [("1", "a")])))
        #expect(call.map(\.offersMe) == [false])
    }

    /// Speaker 1 chosen on Jon's row must not take the name off Jon's lines.
    @Test func aJoinKeepsTheName() throws {
        let sheet = Sheet.make(
            Self.input(
                [
                    Speaker(id: "a", track: .others, ordinal: 1),
                    Speaker(id: "b", track: .others, ordinal: 2, name: "Jon"),
                    Speaker(id: "c", track: .others, ordinal: 3, name: "Cameron"),
                    Speaker(id: "d", track: .others, ordinal: 4),
                ], [("1", "a"), ("2", "b"), ("3", "c"), ("4", "d")]))
        let found = rows(sheet)
        func join(_ row: String, _ other: String) throws -> MeetingSpeakerCorrection {
            let row = try #require(found.first { $0.id == row })
            return sheet.join(row, with: try #require(row.joins.first { $0.id == other }))
        }
        #expect(try join("b", "a") == .join(speaker: "a", into: "b"))
        #expect(try join("a", "b") == .join(speaker: "a", into: "b"))
        #expect(try join("b", "c") == .join(speaker: "b", into: "c"))
        #expect(try join("a", "d") == .join(speaker: "a", into: "d"))
        #expect(
            sheet.announcement(.join(speaker: "a", into: "b")) == "Speaker 1 is the same person as Jon")
    }

    @Test func aTypedNameStaysThroughACorrectionElsewhere() {
        func content(_ speakers: [Speaker]) -> Sheet.Content {
            Sheet.make(Self.input(speakers, speakers.map { ("line-\($0.id)", $0.id) })).content
        }
        let a = Speaker(id: "a", track: .others, ordinal: 1, name: "Jon")
        let b = Speaker(id: "b", track: .others, ordinal: 2)
        let linked = Speaker(id: "b", track: .others, ordinal: 2, personName: "Cameron", personID: "entity:1")
        // Linking a speaker replaces what was typed beside it and leaves the other field alone.
        let typed = ["a": "Jonny", "b": "Cam"]
        let after = Sheet.fields(typed, from: content([a, b]), to: content([a, linked]))
        #expect(after == ["a": "Jonny", "b": "Cameron"])
        // Unlinking empties it again, and an untouched field follows its stored name.
        #expect(Sheet.fields(after, from: content([a, linked]), to: content([a, b])) == ["a": "Jonny", "b": ""])
        var renamed = a
        renamed.name = "Cameron"
        #expect(
            Sheet.fields(["a": "Jon"], from: content([a]), to: content([renamed, b])) == ["a": "Cameron", "b": ""])
    }

    // MARK: The person menu

    private func row(
        offersMe: Bool = false, isMe: Bool = false, person: Sheet.Person? = nil
    ) -> Sheet.Row {
        Sheet.Row(
            id: "a", placeholder: "Speaker 1", name: person?.name ?? "", isEditable: person == nil,
            timeSpoken: "1 minute", longestLineID: nil, person: person, isMe: isMe, offersMe: offersMe)
    }

    @Test func thePersonMenuOffersMeThePeopleTheTypedNameAndTheWayBack() {
        let jon = Sheet.Person(id: "entity:1", name: "Jon")
        let cameron = Sheet.Person(id: "entity:2", name: "Cameron")
        typealias Choice = MeetingPersonChoice
        #expect(Choice.choices(row: row(), query: "", people: [cameron, jon]) == [.person(cameron), .person(jon)])
        #expect(
            Choice.choices(row: row(offersMe: true), query: "", people: [jon]) == [.me, .person(jon)],
            "in the room the menu starts with Me")
        #expect(Choice.choices(row: row(offersMe: true, isMe: true), query: "", people: []) == [.notMe])
        #expect(
            Choice.choices(row: row(person: jon), query: "", people: [jon]) == [.person(jon), .unlink(jon)])
        // The typed name is offered only when nobody has it, once People was read, and never a label of the transcript.
        #expect(Choice.choices(row: row(), query: " Jon ", people: []) == [.add("Jon")])
        #expect(Choice.choices(row: row(), query: "jon", people: [jon]) == [.person(jon)])
        #expect(Choice.choices(row: row(), query: "Jo", people: [jon]) == [.person(jon), .add("Jo")])
        #expect(Choice.choices(row: row(), query: "Jon", people: nil).isEmpty)
        #expect(Choice.choices(row: row(), query: "Speaker 2", people: []).isEmpty)
        #expect(Choice.add("Jon").title == "Add \u{201C}\u{2068}Jon\u{2069}\u{201D} to People")
    }

    @Test func returnTakesTheFirstMatchAndNotMe() {
        let jon = Sheet.Person(id: "entity:1", name: "Jon")
        let choices = MeetingPersonChoice.choices(row: row(offersMe: true), query: "Jo", people: [jon])
        #expect(MeetingPersonChoice.preferred(choices, query: "Jo") == "person:entity:1")
        #expect(MeetingPersonChoice.preferred(choices, query: "") == "me")
        #expect(MeetingPersonChoice.preferred([.me, .add("Jo")], query: "Jo") == "add")
        #expect(MeetingPersonChoice.preferred([], query: "Jo") == nil)
    }

    @Test func aChoiceMakesOneCorrection() {
        let jon = Sheet.Person(id: "entity:1", name: "Jon")
        #expect(MeetingPersonChoice.person(jon).correction(for: row()) == .link(speaker: "a", person: "entity:1"))
        #expect(MeetingPersonChoice.person(jon).correction(for: row(person: jon)) == nil, "already that person")
        #expect(MeetingPersonChoice.unlink(jon).correction(for: row(person: jon)) == .unlink(speaker: "a"))
        #expect(MeetingPersonChoice.add("Jon").correction(for: row()) == .add(speaker: "a", name: "Jon"))
        #expect(MeetingPersonChoice.me.correction(for: row()) == .isMe(speaker: "a", true))
        #expect(MeetingPersonChoice.notMe.correction(for: row()) == .isMe(speaker: "a", false))
    }

    // MARK: Spoken By

    @Test func aLineOffersTheSpeakersOfItsTrackAlsoWithOne() {
        let one = MeetingViewState.make(
            Self.input([Speaker(id: "a", track: .others, ordinal: 1)], [("1", "a"), ("2", nil)]))
        #expect(one.spokenBy.choices == [.others: [.init(id: "a", label: "Speaker 1")]])
        #expect(one.spokenBy.current == ["1": "a"])
        let joined = MeetingViewState.make(
            Self.input(
                [
                    Speaker(id: "a", track: .others, ordinal: 1, name: "Jon"),
                    Speaker(id: "b", track: .others, ordinal: 2, mergedInto: "a"),
                ], [("1", "a"), ("2", "b")]))
        #expect(joined.spokenBy.choices[.others]?.map(\.label) == ["Jon"])
        #expect(joined.spokenBy.current == ["1": "a", "2": "a"])
        // Never your own side of a call, a meeting that is still being written, or one that was not told apart.
        #expect(joined.spokenBy.choices[.me] == nil)
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1)]
        #expect(MeetingViewState.make(Self.input(speakers, [("1", "a")], phase: .writing)).spokenBy.choices.isEmpty)
        #expect(MeetingViewState.make(Self.input([], [("1", nil)])).spokenBy.choices.isEmpty)
        let mine = [Speaker(id: "m", track: .me, ordinal: 1)]
        #expect(MeetingViewState.make(Self.input(mine, [("1", "m")], track: .me)).spokenBy.choices.isEmpty)
        #expect(
            MeetingViewState.make(Self.input(mine, [("1", "m")], track: .me, inPerson: true)).spokenBy.choices[.me]?
                .count == 1)
    }

    @Test func aTurnIsTheLinesUnderOneName() {
        let speakers = [Speaker(id: "a", track: .others, ordinal: 1), Speaker(id: "b", track: .others, ordinal: 2)]
        let state = MeetingViewState.make(
            Self.input(
                speakers, [("1", "a"), ("2", "b"), ("3", "b"), ("4", "b"), ("5", "b"), ("6", "a")], gapAfter: 3))
        for line in ["2", "3", "4"] {
            #expect(MeetingSpokenBy.turn(of: line, in: state.items) == ["2", "3", "4"], "\(line)")
        }
        #expect(MeetingSpokenBy.turn(of: "5", in: state.items) == ["5"], "a gap ends a turn")
        #expect(MeetingSpokenBy.turn(of: "1", in: state.items) == ["1"])
        #expect(MeetingSpokenBy.turn(of: "missing", in: state.items).isEmpty)

        func move(_ line: String, _ wholeTurn: Bool, _ target: MeetingSpokenBy.Target) -> MeetingSpeakerCorrection? {
            MeetingSpokenBy.move(line, wholeTurn: wholeTurn, to: target, in: state)
        }
        #expect(move("3", false, .speaker("a")) == .move(lines: ["3"], to: .speaker("a")))
        #expect(move("3", true, .newSpeaker) == .move(lines: ["2", "3", "4"], to: .newSpeaker))
        #expect(move("3", true, .speaker("b")) == nil, "nothing would change")
        #expect(move("missing", false, .newSpeaker) == nil)
    }
}

@MainActor @Suite(.serialized) struct MeetingSpeakerCorrectionViewTests {
    typealias Reader = MeetingReplayReaderTests
    typealias Sheet = MeetingSpeakersSheetState

    private func lineSpeakers(_ ran: @escaping @MainActor (String) -> Void) -> MeetingLineSpeakers {
        MeetingLineSpeakers(
            choices: [.init(id: "a", label: "Speaker 1"), .init(id: "b", label: "Jon")], current: "b",
            move: { target, wholeTurn in ran("move \(target) \(wholeTurn)") }, ask: { ran("ask \($0)") })
    }

    /// The menu over a line's words: two submenus, the current speaker checked, New Speaker last.
    @Test func theTextMenuHasBothSubmenus() throws {
        var ran: [String] = []
        let items = lineSpeakers { ran.append($0) }.menuItems
        #expect(items.map(\.title) == ["Spoken By", "Whole Turn Spoken By"])
        for item in items {
            let menu = try #require(item.submenu)
            #expect(
                menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                    == ["\u{2068}Speaker 1\u{2069}", "\u{2068}Jon\u{2069}", "New Speaker"])
            #expect(menu.items.map(\.state) == [.off, .on, .off, .off])
            for entry in [menu.items[0], menu.items[3]] {
                _ = (entry.target as? NSObject)?.perform(entry.action, with: entry)
            }
        }
        #expect(
            ran == [
                "move speaker(\"a\") false", "move newSpeaker false", "move speaker(\"a\") true",
                "move newSpeaker true",
            ])
    }

    /// VoiceOver's actions hold no submenu, so both open the question.
    @Test func voiceOverOffersBothMoves() throws {
        var ran: [String] = []
        let row = MeetingRow(
            id: "s0", speaker: .others, time: "0:00", speakerName: "Jon", showsSpeaker: true, text: "Good morning",
            textToken: HaloTokens.Color.ink, speakerHint: nil)
        let (window, host) = Reader.host(
            MeetingRowView(
                row: row, collapsed: false, cited: false, replay: nil, openSpeakers: { ran.append("speakers") },
                menuItems: { [] }, remember: nil, redact: { ran.append("redact") },
                speakers: lineSpeakers { ran.append($0) }))
        defer { window.close() }
        let app = NSApplication.shared
        let enhanced = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(enhanced, with: NSNumber(value: true))
        defer {
            app.perform(enhanced, with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        host.layoutSubtreeIfNeeded()
        let actions = Reader.accessibilityTree(host).flatMap {
            Reader.accessibilityValue($0, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []
        }
        #expect(
            actions.map(\.name) == [
                Sheet.menuTitle, MeetingSpokenBy.title, MeetingSpokenBy.turnTitle, MeetingViewState.redact,
            ])
        actions.forEach(Reader.perform)
        #expect(ran == ["speakers", "ask false", "ask true", "redact"])
    }

    /// Typing, an arrow and Return choose a person without the pointer; a refusal keeps the menu open.
    @Test func thePersonMenuWorksFromTheKeyboard() async throws {
        let people = [Sheet.Person(id: "entity:1", name: "Jon"), Sheet.Person(id: "entity:2", name: "Jonah")]
        var asked: [String] = []
        var chosen: [MeetingPersonChoice] = []
        let row = Sheet.Row(
            id: "a", placeholder: "Speaker 1", name: "", timeSpoken: "1 minute", longestLineID: nil)
        let (window, host) = Reader.host(
            MeetingPersonPicker(
                row: row, typed: "Jon",
                people: { query in
                    asked.append(query)
                    return people
                },
                choose: { choice in
                    chosen.append(choice)
                    return chosen.count > 1
                }), width: 280, height: 320)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        #expect(try await Reader.settle(host) { !asked.isEmpty })
        #expect(asked.first == "Jon", "the menu searches for the name in the field")
        let field = try #require(Reader.all(NSTextField.self, in: host).first { $0.isEditable })
        func key(_ code: UInt16, _ characters: String) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        // Other suites take the focus of the process now and then, so the keys are sent until they are heard. Down stops
        // at the last choice, so sending it twice changes nothing.
        func press(_ keys: [(UInt16, String)], until count: Int) async throws {
            for _ in 0..<60 where chosen.count < count {
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(field)
                try await Task.sleep(for: .milliseconds(100))
                for (code, characters) in keys {
                    try key(code, characters)
                    try await Task.sleep(for: .milliseconds(50))
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            #expect(chosen.count == count)
        }
        try await press([(36, "\r")], until: 1)
        #expect(chosen.first == .person(people[0]), "Return takes the first match")
        try await press([(125, "\u{F701}"), (36, "\r")], until: 2)
        #expect(chosen.last == .person(people[1]), "Down moves to the next one")
    }

    /// The person, join and Separate controls stand beside each field only where corrections are offered, and the
    /// person's page and the joined speaker stand under it.
    @Test func theSheetReadsItsCorrections() throws {
        let state = Sheet(
            content: .speakers([
                .init(
                    id: "a", placeholder: "Speaker 1", name: "Jon", isEditable: false, timeSpoken: "3 minutes",
                    longestLineID: nil, person: .init(id: "entity:1", name: "Jon"),
                    joins: [.init(id: "b", label: "Speaker 2")],
                    joined: [.init(id: "c", label: "Speaker 3", timeSpoken: "1 minute")]),
                .init(
                    id: "b", placeholder: "Speaker 2", name: "", timeSpoken: "1 minute", longestLineID: nil,
                    joins: [.init(id: "a", label: "Jon")]),
            ]), audioKept: true)
        func labels(_ corrections: MeetingSpeakerActions?) -> [String] {
            let (window, host) = Reader.host(
                MeetingSpeakersSheet(state: state, corrections: corrections) { _ in }, width: 520, height: 400)
            defer { window.close() }
            let app = NSApplication.shared
            let enhanced = NSSelectorFromString("setAccessibilityEnhancedUserInterface:")
            app.setValue(true, forKey: "accessibilityEnabled")
            app.perform(enhanced, with: NSNumber(value: true))
            defer {
                app.perform(enhanced, with: NSNumber(value: false))
                app.setValue(false, forKey: "accessibilityEnabled")
            }
            host.layoutSubtreeIfNeeded()
            return Reader.accessibilityTree(host).flatMap { element in
                // A menu button's label is its title, with attributes.
                ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { name in
                    let value = Reader.accessibilityValue(element, name)
                    return value as? String ?? (value as? NSAttributedString)?.string
                }
            }
        }
        let offered = labels(MeetingSpeakerActions(openPerson: { _ in }))
        for expected in [
            "Person for Speaker 1", "Jon", "Person for Speaker 2", "None", "Same Person As, Jon", "Open Jon",
            "Separate Speaker 3", "Speaker 3, 1 minute, joined with Jon",
        ] {
            #expect(offered.contains(expected), "\(expected)")
        }
        #expect(!labels(MeetingSpeakerActions()).contains("Open Jon"), "no page to open without People")
        #expect(!labels(nil).contains("Person for Speaker 1"))
    }
}
