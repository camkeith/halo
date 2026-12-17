import HaloNotes
import Testing

@Suite struct VaultTitleTests {
    @Test func aUniqueStemKeepsItsName() {
        let assigned = VaultTitles.assign(["Work/Agenda.md", "Plan.md"])
        #expect(
            assigned == [
                VaultTitleAssignment(path: "Plan.md", title: "Plan"),
                VaultTitleAssignment(path: "Work/Agenda.md", title: "Agenda"),
            ])
    }

    @Test func aLiveTitlePushesTheImportToItsFolder() {
        let assigned = VaultTitles.assign(["Work/Plan.md"], taken: ["plan"])
        #expect(assigned == [VaultTitleAssignment(path: "Work/Plan.md", title: "Plan (Work)")])
    }

    @Test func theEarlierPathKeepsTheBareTitle() {
        let assigned = VaultTitles.assign(["Work/Plan.md", "Home/Plan.md"])
        #expect(
            assigned == [
                VaultTitleAssignment(path: "Home/Plan.md", title: "Plan"),
                VaultTitleAssignment(path: "Work/Plan.md", title: "Plan (Work)"),
            ])
    }

    @Test func twoImportsAgainstALiveTitleBothTakeTheirFolders() {
        let assigned = VaultTitles.assign(["Work/Plan.md", "Home/Plan.md"], taken: ["plan"])
        #expect(
            assigned == [
                VaultTitleAssignment(path: "Home/Plan.md", title: "Plan (Home)"),
                VaultTitleAssignment(path: "Work/Plan.md", title: "Plan (Work)"),
            ])
    }

    @Test func aTakenSuffixGetsANumber() {
        let assigned = VaultTitles.assign(["Work/Plan.md"], taken: ["plan", "plan (work)"])
        #expect(assigned == [VaultTitleAssignment(path: "Work/Plan.md", title: "Plan (Work) 2")])
    }
}
