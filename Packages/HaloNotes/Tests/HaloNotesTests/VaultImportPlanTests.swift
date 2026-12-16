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

    @Test func anOversizedNoteIsNotPrepared() {
        let prepared = VaultImportPlanner.prepare(
            files: ["Huge.md": "0123456789", "Small.md": "ok"],
            byteLimit: 4)
        #expect(prepared.notes.map(\.path) == ["Small.md"])
        #expect(prepared.oversized == ["Huge.md"])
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
}
