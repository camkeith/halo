import Foundation
import HaloNotes
import Testing

@Suite struct VaultImportPlanTests {
    @Test func appleNotesAttachmentFolderBelongsToItsNote() {
        let plan = VaultImportPlanner.plan(
            files: ["Meeting.md", "Notes/Plan.md", "Readme.txt"],
            directories: ["Meeting", "Notes", ".obsidian"])
        #expect(plan.notes == ["Meeting.md", "Notes/Plan.md"])
        #expect(plan.attachmentFolders == ["Meeting": "Meeting.md"])
        #expect(plan.skipped.contains("Readme.txt"))
    }

    @Test func prepareRewritesTheNearestPlan() {
        let prepared = VaultImportPlanner.prepare(
            files: [
                "Work/Today.md": "See [[Plan#Budget|budget]].\n",
                "Work/Plan.md": "Budget\n",
                "Home/Plan.md": "Other\n",
                ".git/config": "secret",
            ],
            directories: ["Work", "Home", ".git"],
            taken: ["plan"])
        let today = prepared.notes.first { $0.path == "Work/Today.md" }
        let work = prepared.notes.first { $0.path == "Work/Plan.md" }
        #expect(today?.body == "See [[Plan (Work)#Budget|budget]].\n")
        #expect(work?.title == "Plan (Work)")
        #expect(prepared.notes.contains { $0.path == ".git/config" } == false)
        #expect(prepared.oversized.isEmpty)
    }

    @Test func invalidUTF8IsNotPrepared() {
        var bom = Data([0xEF, 0xBB, 0xBF])
        bom.append(contentsOf: Data("See [[Plan]].\n".utf8))
        let prepared = VaultImportPlanner.prepare(files: [
            "Ok.md": bom,
            "Plan.md": Data("Budget\n".utf8),
            "Broken.md": Data([0xFF, 0xFE, 0x61]),
            "Board.canvas": Data([0x00, 0xFF]),
        ])
        #expect(prepared.unreadable == ["Broken.md"])
        #expect(prepared.notes.map(\.path) == ["Ok.md", "Plan.md"])
        #expect(prepared.notes.first { $0.path == "Ok.md" }?.body == "\u{FEFF}See [[Plan]].\n")
        #expect(prepared.oversized.isEmpty)
    }

    @Test func reviewReportsTiesMissesConflictsAndSkips() {
        let prepared = VaultImportPlanner.prepare(
            files: [
                "Home/Plan.md": "Home\n",
                "Work/Plan.md": "Work\n",
                "Other/Today.md": "See [[Plan]] and [[Missing]] and [[Work/Plan]].\n",
                "Readme.txt": "no",
                ".git/config": "x",
                "Board.canvas": "{}",
            ],
            directories: ["Home", "Work", "Other", "Home/Plan", ".git"],
            taken: ["plan"])
        let today = prepared.notes.first { $0.path == "Other/Today.md" }
        #expect(today?.body == "See [[Plan]] and [[Missing]] and [[Plan (Work)]].\n")
        #expect(today?.occurrences.map(\.written) == ["Plan", "Missing", "Work/Plan"])
        #expect(
            today?.occurrences.map(\.status) == [.tied, .unresolved, .resolved("Plan (Work)")])
        let body = (today?.body ?? "") as NSString
        #expect(
            today?.occurrences.allSatisfy { occurrence in
                let slice = body.substring(with: occurrence.range)
                switch occurrence.status {
                case .tied, .unresolved: return slice == occurrence.written
                case .resolved(let title): return slice == title
                }
            } == true)
        #expect(prepared.conflicts == ["Home/Plan.md", "Work/Plan.md"])
        #expect(prepared.skipped.contains("Readme.txt"))
        #expect(prepared.skipped.contains(".git/config"))
        #expect(prepared.opaque == ["Board.canvas"])
        #expect(prepared.attachmentFolders == ["Home/Plan": "Home/Plan.md"])
    }

    @Test func referencedImagesAndPdfsAreAttachmentsWhenTheBytesMatch() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let prepared = VaultImportPlanner.prepare(
            files: [
                "Meeting.md": Data("Notes\n".utf8),
                "Note.md": Data("See ![[shot.png]] and ![[https://example.com/a.png]].\n".utf8),
                "shot.png": jpeg,
                "Meeting/page.png": png,
                "Meeting/evil.png": Data("not a png".utf8),
                "loose.txt": Data("no".utf8),
            ],
            directories: ["Meeting"])
        #expect(
            prepared.attachments
                == [
                    VaultAttachment(path: "Meeting/page.png", notePath: "Meeting.md", contentType: "image/png"),
                    VaultAttachment(path: "shot.png", notePath: "Note.md", contentType: "image/jpeg"),
                ])
        #expect(prepared.rejectedAttachments == ["Meeting/evil.png"])
        let note = prepared.notes.first { $0.path == "Note.md" }
        #expect(note?.occurrences.map(\.written) == ["https://example.com/a.png"])
        #expect(note?.occurrences.map(\.status) == [.unresolved])
        #expect(note?.body.contains("![[shot.png]]") == true)
    }

    @Test func anOversizedNoteIsNotPrepared() {
        let prepared = VaultImportPlanner.prepare(
            files: ["Huge.md": "0123456789", "Small.md": "ok"],
            byteLimit: 4)
        #expect(prepared.notes.map(\.path) == ["Small.md"])
        #expect(prepared.oversized == ["Huge.md"])
    }

    @Test func aListingOnlyOpensClaimedAttachments() {
        var reads: [String] = []
        let notes = ["Meeting.md": Data("Notes\n".utf8), "Note.md": Data("See ![[shot.png]].\n".utf8)]
        let result = VaultImportPlanner.prepare(
            listing: ["Meeting.md", "Note.md", "Meeting/page.png", "shot.png", "unused.png"],
            directories: ["Meeting"], noteBytes: notes
        ) { path in
            reads.append(path)
            return Data([0x89, 0x50, 0x4E, 0x47])
        }
        #expect(reads == ["Meeting/page.png", "shot.png"])
        #expect(result.attachments.map(\.path) == reads)
        #expect(result.skipped == ["unused.png"])
    }

    @Test func hiddenControlTreesAndOpaqueFiles() {
        let plan = VaultImportPlanner.plan(
            files: [".git/config", ".obsidian/app.json", "Board.canvas", "Data.base", "../Secret.md"],
            directories: [".git", "Board"])
        #expect(plan.notes.isEmpty)
        #expect(plan.opaque == ["Board.canvas", "Data.base"])
        #expect(plan.attachmentFolders.isEmpty)
        #expect(plan.skipped.contains(".git/config"))
        #expect(plan.skipped.contains(".obsidian/app.json"))
        #expect(plan.skipped.contains("../Secret.md"))
    }

    /// The store binds each occurrence to a link the index writes and refuses the import when one is left over, so a web
    /// or mail address in Markdown syntax, or a path that names no note, must not be an occurrence.
    @Test func anAddressIsNotAnOccurrence() {
        let body = """
            [site](https://example.com/page) ![remote](https://example.com/a.png) [mail](mailto:cameron@example.com)
            [root](/) <https://example.com> https://example.com/b [[Other]] [other](Other.md) [gone](Gone.md)

            """
        let prepared = VaultImportPlanner.prepare(files: ["Trip.md": body, "Other.md": "hello\n"])
        let trip = prepared.notes.first { $0.path == "Trip.md" }
        #expect(trip?.body == body)
        #expect(trip?.occurrences.map(\.written) == ["Other", "Other.md", "Gone.md"])
        #expect(trip?.occurrences.map(\.status) == [.resolved("Other"), .resolved("Other"), .unresolved])
        let indexed = HaloMarkdown.parse(body).links.filter { $0.targetKey != nil }.map(\.targetRange)
        #expect(trip?.occurrences.map(\.range) == indexed)
    }

    /// A link around an image and text is two occurrences, the outer link first, and each keeps its own range when
    /// both targets are renamed. `VaultReviewedLinkTests` in HaloData binds the same shape in the store.
    @Test func aLinkAroundAnImageIsTwoOccurrences() {
        let body = "[![a](Small.md) small](Full.md) then [b](Last.md)\n"
        let prepared = VaultImportPlanner.prepare(
            files: ["In/Page.md": body, "In/Small.md": "s\n", "In/Full.md": "f\n", "In/Last.md": "l\n"],
            taken: ["small", "full"])
        let page = prepared.notes.first { $0.path == "In/Page.md" }
        #expect(page != nil && page?.body != body)
        #expect(page?.occurrences.map(\.written) == ["Full.md", "Small.md", "Last.md"])
        #expect(page?.occurrences.map(\.range) == HaloMarkdown.parse(page?.body ?? "").links.map(\.targetRange))
    }

    /// Task 2.2's two path-qualified Plan targets in one body, through the planner rather than the rewriter: each
    /// occurrence keeps its own note, its own syntax and a range that slices exactly what was written.
    @Test func twoPathQualifiedTargetsInOneBodyKeepTheirOwnNotes() {
        let prepared = VaultImportPlanner.prepare(
            files: [
                "Home/Plan.md": "Home\n",
                "Work/Plan.md": "Work\n",
                "Other/Today.md": "See [[Home/Plan]] then [[Work/Plan#Budget|budget]] and [w](../Work/Plan.md).\n",
            ],
            directories: ["Home", "Work", "Other"],
            taken: ["plan"])
        let today = prepared.notes.first { $0.path == "Other/Today.md" }
        #expect(
            today?.body
                == "See [[Plan (Home)]] then [[Plan (Work)#Budget|budget]] and [w](Plan%20%28Work%29.md).\n")
        #expect(today?.occurrences.map(\.written) == ["Home/Plan", "Work/Plan", "../Work/Plan.md"])
        #expect(
            today?.occurrences.map(\.status)
                == [.resolved("Plan (Home)"), .resolved("Plan (Work)"), .resolved("Plan (Work)")])
        let body = (today?.body ?? "") as NSString
        #expect(
            today?.occurrences.map { body.substring(with: $0.range) } == [
                "Plan (Home)", "Plan (Work)", "Plan%20%28Work%29.md",
            ])
        #expect(prepared.conflicts == ["Home/Plan.md", "Work/Plan.md"])
    }
}
