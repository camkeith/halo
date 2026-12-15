import AppKit
import HaloNotes
import SwiftUI
import Testing

@testable import HaloUI

/// The inspector, history views and note sheets (design D10, D12, D14, D16): their value
/// state and every sentence they show.
@Suite(.serialized) @MainActor struct InspectorViewStateTests {
    static let clock: NoteClock = {
        var calendar = Calendar(identifier: .gregorian)
        let zone = TimeZone(identifier: "Europe/London") ?? .gmt
        calendar.timeZone = zone
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 16, minute: 30)) ?? Date()
        return NoteClock(now: now, calendar: calendar, locale: Locale(identifier: "en_GB"), timeZone: zone)
    }()

    static func at(day: Int, hour: Int, minute: Int) -> Date {
        clock.calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? Date()
    }

    // MARK: Copy

    @Test func linksCopy() {
        #expect(NoteInspectorCopy.backlinks == "Backlinks")
        #expect(NoteInspectorCopy.outgoing == "Outgoing links")
        #expect(NoteInspectorCopy.notCreatedYet == "Not created yet")
        #expect(NoteInspectorCopy.create == "Create")
        #expect(NoteInspectorCopy.unlinkedMentions == "Unlinked mentions")
        #expect(NoteInspectorCopy.link == "Link")
        #expect(NoteInspectorCopy.linkAll == "Link All")
        #expect(NoteInspectorCopy.embeddedIn == "Embedded in")
        #expect(NoteInspectorCopy.property("status") == "Property status")
        #expect(NoteInspectorCopy.noLinks == "No links yet")
        #expect(NoteInspectorCopy.noHeadings == "No headings")
    }

    @Test func attachmentCaptions() {
        #expect(
            AttachmentRefusal.unsupportedType.message == "Halo keeps images and PDFs in notes. This file wasn't added.")
        #expect(AttachmentRefusal.tooLarge.message == "That file is over 100 MB, so Halo didn't add it.")
    }

    @Test func historyCopy() {
        #expect(
            NoteInspectorCopy.historyFooter
                == "Halo keeps every version for a day, then one an hour for 30 days, then one a day. Save Version keeps one for good."
        )
        #expect(NoteInspectorCopy.noVersions == "No earlier versions")
        #expect(NoteInspectorCopy.restoreVersion == "Restore This Version")
        #expect(NoteInspectorCopy.openAsOf == "Open As Of\u{2026}")
        #expect(NoteInspectorCopy.done == "Done")
        #expect(NoteInspectorCopy.didNotExist == "This note didn't exist yet.")
        #expect(
            NoteInspectorCopy.removeConfirmation(count: 14, title: "Q1 planning")
                == "Remove 14 earlier versions of 'Q1 planning'? The current text stays. Images and PDFs that only these versions use are deleted too. The note's earlier titles stay in its history until you erase the note. This can't be undone."
        )
        #expect(
            NoteInspectorCopy.removeConfirmation(count: 1, title: "A").hasPrefix("Remove 1 earlier version of 'A'?"))
        #expect(NoteInspectorCopy.saveVersionTitle == "Save Version")
        #expect(NoteInspectorCopy.versionName == "Version name")
        #expect(
            NoteInspectorCopy.defaultVersionName(Self.clock.day(Self.at(day: 3, hour: 9, minute: 0)))
                == "Version 3 Dec 2026")
    }

    @Test func templatesCopy() {
        #expect(TemplatesSheetMode.manage.title == "Templates")
        #expect(TemplatesSheetMode.insert.title == "Insert Template")
        #expect(TemplatesSheetMode.newNote.title == "New Note from Template")
        #expect(NoteInspectorCopy.newTemplate == "New Template")
        #expect(NoteInspectorCopy.edit == "Edit")
        #expect(NoteInspectorCopy.moveToTrash == "Move to Trash")
        #expect(TemplatesSheetMode.insert.chooseTitle == "Insert")
        #expect(TemplatesSheetMode.newNote.chooseTitle == "Create Note")
        #expect(TemplatesSheetMode.manage.chooseTitle == nil)
    }

    @Test func bannersAndTimes() {
        let today = Self.at(day: 3, hour: 14, minute: 2)
        #expect(Self.clock.versionTime(today) == "14:02")
        #expect(Self.clock.versionTime(Self.at(day: 1, hour: 9, minute: 5)) == "1 Dec 2026 at 09:05")
        let diff = DiffState(comparedAt: today, lines: [DiffLine(.added, "beta")])
        #expect(DiffView.bannerTitle(diff, clock: Self.clock) == "Comparing 14:02 with the version before")
        let asOf = AsOfState(instant: today, existed: true)
        #expect(AsOfBanner.title(asOf, clock: Self.clock) == "As of 3 Dec 2026 at 14:02")
    }

    // MARK: State

    @Test func authors() {
        #expect(NoteAuthor.owner.label == "You")
        #expect(NoteAuthor.agent.label == "Halo agent")
    }

    @Test func foldedRuns() {
        let unchanged = (1...18).map { DiffLine(.unchanged, "line \($0)") }
        let lines = [DiffLine(.removed, "old")] + unchanged + [DiffLine(.added, "new")]
        let rows = DiffState(comparedAt: Date(), lines: lines).rows
        let folded = rows.compactMap { row -> Int? in if case .folded(_, let count) = row { count } else { nil } }
        #expect(folded == [12])
        #expect(NoteInspectorCopy.folded(12) == "12 unchanged lines")
        #expect(NoteInspectorCopy.folded(1) == "1 unchanged line")
        #expect(rows.count == 1 + 3 + 1 + 3 + 1)
        // Leading and trailing runs keep context only toward the change.
        let edges = DiffState.fold(unchanged + [DiffLine(.added, "x")] + unchanged)
        let counts = edges.compactMap { row -> Int? in if case .folded(_, let count) = row { count } else { nil } }
        #expect(counts == [15, 15])
        // A short run is not folded.
        #expect(DiffState.fold([DiffLine(.added, "a"), DiffLine(.unchanged, "b"), DiffLine(.removed, "c")]).count == 3)
    }

    @Test func diffLineValues() {
        #expect(DiffLine(.added, "beta").accessibilityValue == "Added: beta")
        #expect(DiffLine(.removed, "alpha").accessibilityValue == "Removed: alpha")
        #expect(DiffLine(.unchanged, "same").accessibilityValue == "same")
    }

    @Test func backlinkLine() {
        let line = "Ask [[Q1 plan]] owners"
        let shown = LinkLine.backlink(line: line, linkRange: NSRange(location: 4, length: 11))
        #expect(shown.text == "Ask Q1 plan owners")
        #expect(shown.marked == [NSRange(location: 4, length: 7)])
        #expect((shown.text as NSString).substring(with: shown.marked[0]) == "Q1 plan")

        let two = "- See [[Other|the other]] and [[Q1 plan#Budget|budget]]  "
        let marked = LinkLine.backlink(line: two, linkRange: (two as NSString).range(of: "[[Q1 plan#Budget|budget]]"))
        #expect(marked.text == "- See the other and budget")
        #expect((marked.text as NSString).substring(with: marked.marked[0]) == "budget")
    }

    @Test func backlinkLabels() {
        let line = LinkLine(text: "x", marked: [])
        #expect(BacklinkOccurrence(id: 0, kind: .link, line: line).label == nil)
        #expect(BacklinkOccurrence(id: 0, kind: .embed, line: line).label == "Embedded in")
        #expect(BacklinkOccurrence(id: 0, kind: .property(name: "owner"), line: line).label == "Property owner")
        #expect(LinksPanelState().isEmpty)
    }

    @Test func propertiesMismatchAndUnsupported() {
        let text = "---\ndue: next week\nstatus: draft\nweird: &anchor\n  a: 1\n---\nBody\n"
        let state = PropertiesPanelState.make(FrontMatterReader.read(text), types: ["due": .date])
        let due = state.rows.first { $0.nameKey == "due" }
        #expect(due?.mismatch == "Doesn't match the type date.")
        #expect(state.rows.first { $0.nameKey == "status" }?.mismatch == nil)
        #expect(state.unsupported.map(\.name) == ["weird"])
        #expect(NoteInspectorCopy.editInSource == "Edit in source")
        #expect(PropertyType.allCases.map(\.title) == ["Text", "List", "Number", "Checkbox", "Date", "Link"])
    }

    @Test func outline() {
        let document = HaloMarkdown.parse("# One\n\nText\n\n## Two\n\nMore\n\n### Three\n")
        let state = OutlineState.make(document, caret: 15)
        #expect(state.items.map(\.text) == ["One", "Two", "Three"])
        #expect(state.items.map(\.level) == [1, 2, 3])
        #expect(state.currentID == 1)
        #expect(OutlineState.make(HaloMarkdown.parse("Plain"), caret: 0).items.isEmpty)
    }

    @Test func historyEarlierCount() {
        let rows = (0..<15).map { HistoryRow(id: "v\($0)", createdAt: Date(), author: .owner, message: "Edited") }
        #expect(HistoryPanelState(rows: rows, noteTitle: "Q1 planning").earlierCount == 14)
        #expect(HistoryPanelState(rows: [], noteTitle: "x").earlierCount == 0)
    }

    // MARK: Views lay out

    @Test func viewsLayOut() {
        let state = NoteInspectorState(
            properties: PropertiesPanelState.make(
                FrontMatterReader.read("---\ndue: next week\n---\n"), types: ["due": .date]),
            links: LinksPanelState(
                backlinks: [
                    BacklinkGroup(
                        id: "c", title: "C",
                        occurrences: [
                            BacklinkOccurrence(
                                id: 0, kind: .link,
                                line: LinkLine.backlink(
                                    line: "Ask [[Q1 plan]] owners", linkRange: NSRange(location: 4, length: 11))
                            )
                        ])
                ], outgoing: ["Budget"], unresolved: ["Hiring loop"],
                mentions: [
                    MentionHit(
                        id: "m", noteID: "d", noteTitle: "D", line: LinkLine(text: "Q1 plan said yes", marked: []))
                ]),
            outline: OutlineState.make(HaloMarkdown.parse("# One\n## Two\n"), caret: 0),
            history: HistoryPanelState(
                rows: [
                    HistoryRow(
                        id: "a", createdAt: Self.at(day: 3, hour: 14, minute: 2), author: .owner, message: "Edited",
                        name: "Before review")
                ],
                noteTitle: "Q1 plan"))
        for tab in NoteInspectorTab.allCases {
            let view = NSHostingView(
                rootView: NoteInspectorView(
                    tab: .constant(tab), state: state, clock: Self.clock, actions: NoteInspectorActions(),
                    mentionsExpanded: true))
            view.frame = NSRect(x: 0, y: 0, width: 320, height: 600)
            view.layoutSubtreeIfNeeded()
            #expect(view.fittingSize.width > 0)
        }
        let others: [AnyView] = [
            AnyView(
                DiffView(
                    state: DiffState(comparedAt: Date(), lines: [DiffLine(.added, "x")]), clock: Self.clock,
                    restore: {}, done: {})),
            AnyView(AsOfMissingView(state: AsOfState(instant: Date(), existed: false), clock: Self.clock, done: {})),
            AnyView(SaveVersionSheet(defaultName: "Version 3 Dec 2026", save: { _ in }, cancel: {})),
            AnyView(
                TemplatesSheet(
                    mode: .manage, templates: [TemplateRow(id: "t", title: "Daily")], actions: TemplatesSheetActions())),
            AnyView(TemplatesSheet(mode: .insert, templates: [], actions: TemplatesSheetActions())),
            AnyView(AttachmentRefusalCaption(refusal: .tooLarge, dismiss: {})),
        ]
        for view in others {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height > 0)
        }
    }
}
