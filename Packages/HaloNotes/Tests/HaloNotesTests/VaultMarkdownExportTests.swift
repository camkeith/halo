import Foundation
import HaloNotes
import Testing

@Suite struct VaultMarkdownExportTests {
    @Test func markdownUsesTheFileExtensionInBothExports() throws {
        let body = "[day](Day%201.md#Time) [[Day 1#Time]] ![map](map.png)"
        let notes = [
            VaultExportNote(
                id: "a", title: "Today", folder: "Work", body: body,
                attachments: [.init(name: "map.png", bytes: Data(), id: "map")]),
            VaultExportNote(id: "b", title: "Day 1", folder: "Home", body: ""),
        ]
        let files = try VaultMarkdownExport.files(notes, name: keepProposed)
        let direct = try #require(files.first { $0.path == "Work/Today.md" })
        let plan = try VaultMarkdownExport.plan(notes, name: keepProposed)
        let links = HaloMarkdown.parse(body).links
        let planned = try plan.render(
            noteID: "a", body: body,
            occurrences: links.map {
                .init(range: $0.range, target: $0.target == "map.png" ? .attachment("map") : .note("b"))
            })
        for file in [direct, planned] {
            let text = String(decoding: file.bytes, as: UTF8.self)
            #expect(text.contains("[day](../Home/Day%201.md#Time) [[../Home/Day 1#Time]] ![map](Today/map.png)"))
        }
    }

    @Test func emptyImageRangeLeavesTheBodyUntouched() throws {
        let body = "![map](map.png)"
        let note = VaultExportNote(
            id: "a", title: "Today", folder: "", body: body,
            attachments: [.init(name: "map.png", bytes: Data(), id: "map")])
        let plan = try VaultMarkdownExport.plan([note], name: keepProposed)
        let file = try plan.render(
            noteID: "a", body: body,
            occurrences: [.init(range: NSRange(location: 0, length: 0), target: .attachment("map"))])
        #expect(String(decoding: file.bytes, as: UTF8.self).hasSuffix(body))
        #expect(file.linksLeftAsWritten == 1)
    }

    @Test func linksBecomeRelativePathsAndTheLibraryIdIsWritten() throws {
        let notes = [
            VaultExportNote(
                id: "note-a", title: "Today", folder: "Work",
                body: "---\r\nowner: me\r\n---\r\nSee [[Plan#Budget|budget]] and ![[shot.png]].\r\nNext.\r\n",
                attachments: [VaultExportAttachment(name: "shot.png", bytes: Data([0x89, 0x50, 0x4E, 0x47]))]),
            VaultExportNote(id: "note-b", title: "Plan", folder: "Home", body: "Budget\n"),
        ]
        let files = try VaultMarkdownExport.files(notes, name: keepProposed)
        let today = try #require(files.first { $0.path == "Work/Today.md" })
        let text = String(decoding: today.bytes, as: UTF8.self)
        #expect(text.contains("halo-id: note-a"))
        #expect(text.contains("owner: me"))
        #expect(text.contains("See [[../Home/Plan#Budget|budget]] and ![[Today/shot.png]].\r\nNext.\r\n"))
        let shot = try #require(files.first { $0.path == "Work/Today/shot.png" })
        #expect(shot.bytes == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(files.contains { $0.path == "Home/Plan.md" })
        #expect(!files.contains { $0.path.contains("dictation") || $0.path.contains("Audio") })
    }

    @Test func exactOccurrenceTargetsUseTheSharedPathPlan() throws {
        let body = "[[Plan#Heading|home]] [[Plan|work]] [[Plan|unresolved]] ![[Photo.png|Map]]"
        let links = HaloMarkdown.parse(body).links
        let home = VaultExportNote(
            id: "home", title: "Plan", folder: "Home", body: "",
            attachments: [VaultExportAttachment(name: "Photo.png", bytes: Data(), id: "photo")])
        let notes = [
            home,
            VaultExportNote(id: "work", title: "Plan", folder: "Work", body: ""),
            VaultExportNote(id: "source", title: "Today", folder: "Other", body: body),
        ]
        let plan = try VaultMarkdownExport.plan(notes) { _, proposed, _ in proposed }
        let rewritten = try plan.render(
            noteID: "source", body: body,
            occurrences: [
                .init(range: links[0].range, target: .note("home")),
                .init(range: links[1].range, target: .note("work")),
                .init(range: links[2].range, target: nil),
                .init(range: links[3].range, target: .attachment("photo")),
            ])
        let text = String(decoding: rewritten.bytes, as: UTF8.self)
        #expect(rewritten.path == "Other/Today.md")
        #expect(plan.attachmentPaths["photo"] == "Home/Plan/Photo.png")
        #expect(text.contains("[[../Home/Plan#Heading|home]]"))
        #expect(text.contains("[[../Work/Plan|work]]"))
        #expect(text.contains("[[Plan|unresolved]]"))
        #expect(text.contains("![[../Home/Plan/Photo.png|Map]]"))
    }

    @Test func aTiedTitleIsLeftAsWritten() throws {
        let notes = [
            VaultExportNote(id: "a", title: "Today", folder: "", body: "See [[Plan]].\n"),
            VaultExportNote(id: "b", title: "Plan", folder: "Home", body: "Home\n"),
            VaultExportNote(id: "c", title: "Plan", folder: "Work", body: "Work\n"),
        ]
        let files = try VaultMarkdownExport.files(notes, name: keepProposed)
        let today = try #require(files.first { $0.path == "Today.md" })
        let text = String(decoding: today.bytes, as: UTF8.self)
        #expect(text.contains("See [[Plan]].\n"))
    }

    @Test func duplicateNotesAndEmptyComponentsAreRefused() {
        let note = VaultExportNote(id: "a", title: "Plan", folder: "", body: "x")
        #expect(throws: VaultMarkdownExport.VaultExportError.duplicateNote) {
            try VaultMarkdownExport.files([note, note], name: keepProposed)
        }
        #expect(throws: VaultMarkdownExport.VaultExportError.invalidPath) {
            try VaultMarkdownExport.files(
                [VaultExportNote(id: "a", title: "Plan", folder: "Work//Deep", body: "x")], name: keepProposed)
        }
    }

    private func keepProposed(_ parent: String, _ proposed: String, _ identity: String) -> String {
        _ = parent
        _ = identity
        return proposed
    }
}
