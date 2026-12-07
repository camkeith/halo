import Foundation
import Testing

@testable import HaloUI

@Suite struct LibraryViewStateTests {
    private let zone = TimeZone(secondsFromGMT: 0)!
    private let older = Date(timeIntervalSince1970: 1_700_000_000)
    private let newer = Date(timeIntervalSince1970: 1_700_000_300)
    /// Every kind visible, as a later build with Notes and Meetings shipped.
    private let allKinds = LibrarySectionRegistry(shipped: [.home, .notes, .meetings, .dictations])

    @Test func homeIsEmptyOnlyWhenAllVisibleCountsAreZero() {
        #expect(state(.home, .empty, allKinds).isEmpty)
        let meetings = LibrarySnapshot(meetings: [item("m", "Standup", older)])
        #expect(!state(.home, meetings, allKinds).isEmpty)
        let notes = LibrarySnapshot(notes: [item("n", "Shopping", older)])
        #expect(!state(.home, notes, allKinds).isEmpty)
        let dictations = LibrarySnapshot(dictations: [item("d", "Dictation", older)])
        #expect(!state(.home, dictations, allKinds).isEmpty)
    }

    @Test func hiddenKindsDoNotFillHome() {
        let hidden = LibrarySnapshot(meetings: [item("m", "Standup", older)], notes: [item("n", "Shopping", older)])
        let home = state(.home, hidden, .shipping)
        #expect(home.isEmpty)
        #expect(home.rows.isEmpty)
    }

    @Test func eachSectionIsEmptyOnItsOwnCount() {
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", older)],
            notes: [],
            dictations: [item("d", "Dictation", newer)]
        )
        #expect(!state(.meetings, snapshot, allKinds).isEmpty)
        #expect(state(.notes, snapshot, allKinds).isEmpty)
        #expect(!state(.dictations, snapshot, allKinds).isEmpty)
        #expect(state(.meetings, .empty, allKinds).isEmpty)
        #expect(state(.notes, .empty, allKinds).isEmpty)
        #expect(state(.dictations, .empty, allKinds).isEmpty)
    }

    @Test func nonEmptySectionListsTitleAndTimestampNewestFirst() {
        let middle = Date(timeIntervalSince1970: 1_700_000_100)
        let snapshot = LibrarySnapshot(
            meetings: [item("m", "Standup", middle), item("a", "Alpha", older), item("b", "Beta", older)],
            notes: [item("n", "Shopping", newer)],
            dictations: [item("d", "Dictation", older)]
        )
        let home = state(.home, snapshot, allKinds)
        #expect(home.rows.map(\.title) == ["Shopping", "Standup", "Dictation", "Beta", "Alpha"])
        #expect(
            home.rows.map(\.timestamp) == [
                "2023-11-14 22:18", "2023-11-14 22:15", "2023-11-14 22:13", "2023-11-14 22:13", "2023-11-14 22:13",
            ]
        )
        // Same instant: id "d" before "b" before "a".
        #expect(home.rows.map(\.id) == ["note:n", "meeting:m", "dictation:d", "meeting:b", "meeting:a"])

        let meetings = state(.meetings, snapshot, allKinds)
        #expect(meetings.rows.map(\.title) == ["Standup", "Beta", "Alpha"])
        #expect(meetings.rows.map(\.id) == ["meeting:m", "meeting:b", "meeting:a"])

        let notes = state(.notes, snapshot, allKinds)
        #expect(notes.rows.map(\.title) == ["Shopping"])
        #expect(notes.rows.map(\.timestamp) == ["2023-11-14 22:18"])

        let dictations = state(.dictations, snapshot, allKinds)
        #expect(dictations.rows.map(\.title) == ["Dictation"])
        #expect(dictations.rows.map(\.timestamp) == ["2023-11-14 22:13"])
    }

    @Test func itemsTakeTheirListsKindAndDictationsShowTheirPreview() {
        let snapshot = LibrarySnapshot(
            dictations: [LibraryItem(id: "d", title: "Dictation", createdAt: older, preview: "Send the pricing deck")])
        let dictation = state(.dictations, snapshot, .shipping)
        #expect(dictation.items.map(\.kind) == [.dictation])
        #expect(dictation.rows.map(\.title) == ["Send the pricing deck"])
        let item = LibraryItem(id: "n", title: "Plan", createdAt: older)
        #expect(item.kind == .note && item.folderID == nil && item.tagIDs.isEmpty && item.preview == nil)
    }

    @Test func shippingSidebarIsHomeAndDictations() {
        #expect(LibrarySectionRegistry.shipping.visibleSections.map(\.title) == ["Home", "Dictations"])
        let copies: [(LibrarySection, String, String)] = [
            (.home, "Nothing here yet", "Dictations you make on this Mac appear here."),
            (.meetings, "No meetings yet", "Meetings you record on this Mac appear here."),
            (.notes, "No notes yet", "Notes you keep on this Mac appear here."),
            (.dictations, "No dictations yet", "Hold Fn in another app. The dictation appears here."),
        ]
        for (section, title, sentence) in copies {
            let state = state(section, .empty, allKinds)
            #expect(state.emptyTitle == title)
            #expect(state.emptySentence == sentence)
            #expect(state.navigationTitle == section.title)
            #expect(state.rows.isEmpty)
        }
    }

    private func state(
        _ section: LibrarySection, _ snapshot: LibrarySnapshot, _ registry: LibrarySectionRegistry
    ) -> LibraryViewState {
        LibraryViewState(section: section, snapshot: snapshot, registry: registry, timeZone: zone)
    }

    private func item(_ id: String, _ title: String, _ createdAt: Date) -> LibraryItem {
        LibraryItem(id: id, title: title, createdAt: createdAt)
    }
}
