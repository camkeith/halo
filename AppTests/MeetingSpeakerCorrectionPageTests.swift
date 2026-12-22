import AppKit
import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// The meeting page's speaker corrections over a real store (add-meeting-speakers slice 2): each is one step on the
/// window's undo stack, and Redo brings back what Undo took.
@MainActor @Suite struct MeetingSpeakerCorrectionPageTests {
    private static let date = Date(timeIntervalSince1970: 1_766_000_000)

    @MainActor private final class Page {
        let temporary: TemporaryStore
        let undo = UndoManager()
        let model: MeetingPageModel
        var opened: [String] = []
        var added = 0
        var problems: [MeetingSpeakerUndoProblem] = []
        let id: String

        /// A finished call: Speaker 1, Speaker 2, Speaker 2, Speaker 1.
        init() async throws {
            let temporary = try await TemporaryStore()
            let store = temporary.store
            let id = try await store.finishedMeeting(
                at: MeetingSpeakerCorrectionPageTests.date,
                turns: [(.others, "Hello."), (.others, "Good morning."), (.others, "Shall we?"), (.others, "Yes.")])
            let lines = try await store.meetingSegments(id: id)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: zip(lines, [0, 1, 1, 0]).map {
                    MeetingSegmentDraft(startMs: $0.startMs, endMs: $0.endMs, text: $0.text, speaker: $1)
                }, engine: "parakeetUltra", ms: 1)
            var context = MeetingPageContext(
                store: store, coordinator: nil, languageSupport: { _ in .live }, echoModel: { .downloaded },
                downloadEchoModel: {}, openMeetingAudio: {}, onChanged: {})
            let box = Box()
            context.openPerson = { box.page?.opened.append($0) }
            context.onPersonAdded = { box.page?.added += 1 }
            context.onUndoProblem = { problem, _ in box.page?.problems.append(problem) }
            self.temporary = temporary
            self.id = id
            model = MeetingPageModel(id: id, context: context)
            box.page = self
            // One step for each correction, as one event gives them in the app.
            undo.groupsByEvent = false
            model.undoManager = undo
            await model.refresh()
        }

        @MainActor private final class Box { weak var page: Page? }

        var store: LocalStore { temporary.store }

        var names: [String] {
            (model.state?.items ?? []).compactMap { if case .row(let row) = $0 { row.speakerName } else { nil } }
        }

        var rows: [MeetingSpeakersSheetState.Row] {
            if case .speakers(let rows)? = model.state?.speakers.content { rows } else { [] }
        }

        var lines: [String] {
            (model.state?.items ?? []).compactMap { if case .row(let row) = $0 { row.id } else { nil } }
        }

        func correct(_ correction: MeetingSpeakerCorrection) async -> Bool {
            undo.beginUndoGrouping()
            defer { undo.endUndoGrouping() }
            return await model.correct(correction)
        }

        func until(_ condition: () async -> Bool) async -> Bool {
            for _ in 0..<500 {
                if await condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return await condition()
        }

        /// Redo Final Transcript with the same people, hearing each line's words followed by `more`.
        func redo(adding more: String = "") async throws {
            let lines = try await store.meetingSegments(id: id)
            try await store.replaceSegments(
                meetingID: id, track: .others,
                with: zip(lines, [0, 1, 1, 0]).map {
                    MeetingSegmentDraft(startMs: $0.startMs, endMs: $0.endMs, text: $0.text + more, speaker: $1)
                }, engine: "parakeetUltra", ms: 1)
            await model.refresh()
        }

        func people() async -> [String] { (await model.people(matching: "") ?? []).map(\.name) }
    }

    @Test func aPersonIsAddedAndLinkedInOneStep() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        #expect(page.names == ["Speaker 1", "Speaker 2", "Speaker 2", "Speaker 1"])
        #expect(await page.correct(.add(speaker: page.rows[0].id, name: "Jon")))
        #expect(page.names == ["Jon", "Speaker 2", "Speaker 2", "Jon"])
        #expect(await page.people() == ["Jon"] && page.added == 1)
        #expect(page.undo.undoActionName == "Link Speaker")
        let person = try #require(page.rows[0].person)
        page.model.actions.speakers.openPerson?(person.id)
        #expect(page.opened == [person.id])

        page.undo.undo()
        #expect(await page.until { page.names.first == "Speaker 1" })
        #expect(await page.until { await page.people().isEmpty }, "the person nobody else asked for goes too")
        page.undo.redo()
        #expect(await page.until { page.names.first == "Jon" })
        #expect(await page.people() == ["Jon"] && page.rows[0].person?.id == person.id)
        #expect(page.problems.isEmpty)
    }

    @Test func aRefusedPersonIsNotAdded() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        #expect(await !page.correct(.add(speaker: page.rows[0].id, name: "jon@example.com")))
        #expect(await !page.correct(.add(speaker: "missing", name: "Jon")))
        #expect(await page.people().isEmpty && page.added == 0)
        #expect(await !page.correct(.link(speaker: page.rows[0].id, person: "entity:missing")))
        #expect(page.names.first == "Speaker 1")
    }

    @Test func aTurnMovesToANewSpeakerAndBack() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        let state = try #require(page.model.state)
        let move = MeetingSpeakerCorrection.move(lines: [page.lines[1], page.lines[2]], to: .newSpeaker)
        #expect(state.spokenBy.choices[.others]?.map(\.label) == ["Speaker 1", "Speaker 2"])
        #expect(await page.correct(move))
        #expect(page.names == ["Speaker 1", "Speaker 3", "Speaker 3", "Speaker 1"])
        #expect(page.undo.undoActionName == "Change Speaker")
        page.undo.undo()
        #expect(await page.until { page.names == ["Speaker 1", "Speaker 2", "Speaker 2", "Speaker 1"] })
        #expect(page.rows.count == 2, "the empty speaker is not listed")
        page.undo.redo()
        #expect(await page.until { page.names == ["Speaker 1", "Speaker 3", "Speaker 3", "Speaker 1"] })
        #expect(page.problems.isEmpty)
    }

    /// Redo Final Transcript writes new lines: the move stays on them, and its Undo says it is no longer possible.
    @Test func aRedoneTranscriptKeepsTheMoveAndEndsItsUndo() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        #expect(await page.correct(.move(lines: [page.lines[1]], to: .speaker(page.rows[0].id))))
        let before = page.lines
        try await page.redo(adding: " Right.")
        #expect(Set(page.lines).isDisjoint(with: before))
        #expect(page.names == ["Speaker 1", "Speaker 1", "Speaker 2", "Speaker 1"])
        page.undo.undo()
        #expect(await page.until { page.problems == [.gone] })
        #expect(page.names == ["Speaker 1", "Speaker 1", "Speaker 2", "Speaker 1"])
    }

    /// A Redo that hears every line as before writes nothing: the moved line is still that line, so its Undo holds.
    @Test func aRedoThatChangesNothingKeepsTheUndo() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        #expect(await page.correct(.move(lines: [page.lines[1]], to: .speaker(page.rows[0].id))))
        let before = page.lines
        try await page.redo()
        #expect(page.lines == before)
        #expect(page.names == ["Speaker 1", "Speaker 1", "Speaker 2", "Speaker 1"])
        page.undo.undo()
        #expect(await page.until { page.names == ["Speaker 1", "Speaker 2", "Speaker 2", "Speaker 1"] })
        #expect(page.problems.isEmpty)
    }

    @Test func aJoinAndASeparation() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        let (first, second) = (page.rows[0].id, page.rows[1].id)
        let jon = try await person("Jon", in: page)
        #expect(await page.correct(.link(speaker: second, person: jon)))
        #expect(await page.correct(.join(speaker: first, into: second)))
        #expect(page.names == ["Jon", "Jon", "Jon", "Jon"])
        #expect(page.rows.map(\.id) == [second] && page.rows[0].joined.map(\.label) == ["Speaker 1"])
        #expect(await page.correct(.separate(speaker: first)))
        #expect(page.names == ["Speaker 1", "Jon", "Jon", "Speaker 1"])
        page.undo.undo()
        #expect(await page.until { page.names == ["Jon", "Jon", "Jon", "Jon"] })
        page.undo.undo()
        #expect(await page.until { page.names == ["Speaker 1", "Jon", "Jon", "Speaker 1"] })
        #expect(await page.correct(.unlink(speaker: second)))
        #expect(page.names == ["Speaker 1", "Speaker 2", "Speaker 2", "Speaker 1"])
    }

    private func person(_ name: String, in page: Page) async throws -> String {
        try await page.store.createGraphIdentity(kind: .person, displayName: name, at: Self.date).identity.id
    }

    /// Two people with one name say what sets them apart, and one named like a label of the transcript is not offered.
    @Test func thePersonMenuTellsTwoPeopleWithOneNameApart() async throws {
        let page = try await Page()
        defer { page.temporary.remove() }
        for name in ["Jon", "Jon", "Cameron", "Others"] { _ = try await person(name, in: page) }
        let people = try #require(await page.model.people(matching: ""))
        #expect(people.map(\.name) == ["Cameron", "Jon", "Jon"])
        #expect(people[0].hint == nil && people[1].hint != nil && people[2].hint != nil)
        #expect(await page.model.people(matching: "cam")?.map(\.name) == ["Cameron"])
    }
}
