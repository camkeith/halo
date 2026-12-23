import Foundation
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

/// What each change card says, done, waiting and closed (add-agent-tools D14, 2.5, 3.5).
@Suite @MainActor struct AskChangeSentenceTests {
    private func record(
        _ tool: AgentToolName, _ state: AskStepState = .applied, count: Int = 1, item: AgentItem? = nil,
        title: String? = nil, _ fill: (inout AskChangeDetails) -> Void
    ) -> AskChangeRecord {
        var details = AskChangeDetails()
        fill(&details)
        return AskChangeRecord(
            step: AskStepRecord(
                id: "step", replyID: "reply", ordinal: 1, turnID: "turn", tool: tool.rawValue, serverID: nil,
                state: state, itemKind: item?.kind, itemID: item?.id, itemCount: count, arguments: nil,
                createdAt: .now, undoState: state == .applied ? .available : nil),
            title: title, folder: nil, isTrashed: false, before: nil, after: nil, editedSince: false, details: details)
    }

    private func text(_ record: AskChangeRecord) -> String {
        AskChangeSentence(record, locale: Locale(identifier: "en_US")).text
    }

    @Test func oneNoteIsNamed() {
        let plan = AskChangeDetails.Item(kind: "note", name: "Harbor plan")
        #expect(text(record(.editNote) { $0.items = [plan] }) == "Edited Harbor plan")
        #expect(text(record(.editNote, .proposed) { $0.items = [plan] }) == "Halo wants to edit Harbor plan")
        #expect(
            text(record(.moveToTrash, .declined) { $0.items = [plan] }) == "Halo wanted to move Harbor plan to Trash")
        let renamed = record(.rename) {
            $0.items = [plan]
            ($0.renamedFrom, $0.renamedTo) = ("Test plan", "Harbor plan")
        }
        #expect(text(renamed) == "Renamed Test plan to Harbor plan")
        #expect(
            text(record(.editNote) { $0.items = [.init(kind: "note", name: nil)] }) == "Edited a note that was deleted")
        #expect(text(record(.editNote) { $0.items = [.init(kind: "note", name: "")] }) == "Edited Note")
    }

    @Test func aMoveNamesItsFolderAndCountsItsNotes() {
        let items = ["First", "Second", nil].map { AskChangeDetails.Item(kind: "note", name: $0) }
        let moved = record(.moveNotes, count: 3) {
            $0.items = items
            $0.folder = "Moving"
        }
        #expect(text(moved) == "Moved 3 notes to Moving")
        #expect(AskChangeSentence(moved).names == ["First", "Second"])
        let gone = record(.moveNotes) {
            $0.items = [items[0]]
            $0.folder = ""
        }
        #expect(text(gone) == "Moved First to a folder that was deleted")
        #expect(text(record(.moveNotes) { $0.items = [items[0]] }) == "Took First out of its folder")
        #expect(text(record(.moveNotes, count: 2) { $0.items = items }) == "Took 2 notes out of their folders")
        // Once the card is closed the folder is not known any more.
        #expect(text(record(.moveNotes, .failed) { $0.items = [items[0]] }) == "Halo wanted to move First")
    }

    @Test func tagsAreListed() {
        func tagged(_ add: [String], _ remove: [String], _ state: AskStepState = .applied) -> String {
            text(
                record(.tagNotes, state) {
                    $0.items = [.init(kind: "note", name: "Plan")]
                    ($0.addedTags, $0.removedTags) = (add, remove)
                })
        }
        #expect(tagged(["a", "b", "c"], []) == "Tagged Plan with #a, #b and #c")
        #expect(tagged([], ["old"], .proposed) == "Halo wants to remove #old from Plan")
        #expect(tagged(["new"], ["old"]) == "Tagged Plan with #new and removed #old")
        #expect(tagged([], []) == "Changed the tags of Plan")
    }

    @Test func trashNamesEachKind() {
        func trashed(_ items: [AskChangeDetails.Item]) -> String {
            text(record(.moveToTrash, count: items.count) { $0.items = items })
        }
        #expect(trashed([.init(kind: "dictation", name: "Buy lamps")]) == "Moved the dictation Buy lamps to Trash")
        #expect(trashed([.init(kind: "chat", name: "Old chat")]) == "Moved the chat Old chat to Trash")
        #expect(trashed([.init(kind: "meeting", name: "")]) == "Moved a meeting to Trash")
        #expect(
            trashed([.init(kind: "meeting", name: "A"), .init(kind: "meeting", name: "B")])
                == "Moved 2 meetings to Trash")
        #expect(
            trashed([.init(kind: "meeting", name: "A"), .init(kind: "note", name: "B")]) == "Moved 2 items to Trash")
    }

    @Test func actionItemsPeopleAndWords() {
        func action(_ fields: AgentChange.ActionFields, _ state: AskStepState = .applied) -> String {
            text(
                record(.changeActionItem, state) {
                    $0.items = [.init(kind: "action", name: "Send the deck")]
                    $0.action = fields
                })
        }
        #expect(action(.init(status: "done")) == "Marked Send the deck as done")
        #expect(action(.init(status: "dismissed")) == "Dismissed Send the deck")
        #expect(
            action(.init(owner: "Jon", dueDay: "2026-12-24"), .proposed)
                == "Halo wants to change Send the deck: owner Jon and due Thu, Dec 24")
        #expect(action(.init(owner: "", dueDay: "")) == "Changed Send the deck: no owner and no due date")
        // A new text is named beside a status, or the card would read as one that only marks the item.
        #expect(
            action(.init(text: "Send the slides"), .proposed) == "Halo wants to change the text of Send the deck")
        #expect(
            action(.init(text: "Send the slides", owner: "Jon", status: "done"), .proposed)
                == "Halo wants to change the text of Send the deck and mark it as done: owner Jon")
        #expect(
            action(.init(text: "Send the deck", status: "dismissed"))
                == "Changed the text of Send the deck and dismissed it")

        func person(_ state: AskStepState = .applied, _ fill: (inout AskChangeDetails) -> Void) -> String {
            text(record(.savePerson, state, fill))
        }
        #expect(
            person {
                $0.person = "Jon Bell"
                $0.company = "Harbor Labs"
            } == "Added Jon Bell at Harbor Labs")
        #expect(person(.proposed) { $0.person = "Jon Bell" } == "Halo wants to add Jon Bell to People")
        let company = record(.savePerson) {
            $0.person = "Harbor Labs"
            $0.isCompany = true
        }
        #expect(AskChangeSentence(company).kind == .company && text(company) == "Added Harbor Labs")
        #expect(text(record(.saveWord) { $0.word = "Kestrel" }) == "Added Kestrel to your dictionary")
        #expect(text(record(.saveWord) { $0.snippet = "my address" }) == "Added the snippet my address")
        #expect(
            text(record(.saveWord, .proposed) { $0.snippet = "my address" })
                == "Halo wants to add the snippet my address")
        #expect(text(record(.saveWord) { _ in }) == "Added a word to your dictionary")
    }

    /// Nothing says it is done while it is being written.
    @Test func aChangeUnderWayIsNotCalledDone() {
        let plan = AskChangeDetails.Item(kind: "note", name: "Harbor plan")
        #expect(text(record(.rename, .running, title: "Harbor plan") { _ in }) == "Changing your library")
        let card = record(.moveToTrash, .running) {
            $0.items = [plan]
            $0.proposal = AgentProposal(
                change: .trash([.init(kind: "note", id: "n")]), since: 1, hasReadOutsideText: true)
        }
        #expect(text(card) == "Halo wants to move Harbor plan to Trash")
        #expect(text(record(.createNote, .running) { _ in }) == "Creating a note")
        #expect(text(record(.addToNote, .running, title: "Harbor plan") { _ in }) == "Added to Harbor plan")
    }

    /// Open is offered for one item that has a page, and never for a change of several or one that waits on nothing.
    @Test func openShowsTheOneItem() {
        let note = AgentItem(kind: "note", id: "n")
        #expect(AskViewInputs.openedItem(record(.editNote, item: note, title: "Plan") { _ in }) == note)
        #expect(AskViewInputs.openedItem(record(.moveNotes, count: 2, item: note, title: "Plan") { _ in }) == nil)
        #expect(AskViewInputs.openedItem(record(.editNote, item: note) { _ in }) == nil)
        #expect(
            AskViewInputs.openedItem(
                record(.savePerson, item: .init(kind: "graph_identity", id: "7"), title: "Jon") { _ in })
                == AgentItem(kind: "person", id: "entity:7"))
        #expect(
            AskViewInputs.openedItem(record(.rename, item: .init(kind: "folder", id: "f"), title: "Work") { _ in })
                == nil)
    }

    @Test func voiceOverHearsAWaitingCard() {
        let waiting = record(.moveToTrash, .proposed) { $0.items = [.init(kind: "note", name: "Harbor plan")] }
        #expect(AskViewInputs.changeAnnouncement(waiting) == "Halo wants to move Harbor plan to Trash")
    }
}
