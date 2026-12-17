import Foundation
import HaloNotes
import Testing

@Suite struct VaultLinkTests {
    private let notes = ["Plan.md", "Work/Plan.md", "Work/Deep/Plan.md", "Meetings/Agenda.md"]

    @Test func bareNameUsesTheShortestPath() {
        #expect(VaultLinks.resolve("Plan", from: "Work/Today.md", among: notes) == .note("Plan.md"))
        #expect(VaultLinks.resolve("plan.md", from: "Work/Today.md", among: notes) == .note("Plan.md"))
    }

    @Test func theNearestEqualPathWins() {
        let plans = ["Home/Plan.md", "Work/Plan.md"]
        #expect(VaultLinks.resolve("Plan", from: "Work/Today.md", among: plans) == .note("Work/Plan.md"))
    }

    @Test func importRewritesTheNearestPlanWithoutTouchingTheLibraryTitle() {
        let before = "See [[Plan#Budget|budget]].\n"
        let change = VaultLinks.rewritingImport(
            in: before, from: "Work/Today.md", notes: ["Home/Plan.md", "Work/Plan.md", "Work/Today.md"],
            taken: ["plan"])
        #expect(change.text == "See [[Plan (Work)#Budget|budget]].\n")
    }

    @Test func equalShortestPathsStayTied() {
        let tied = ["Work/Plan.md", "Home/Plan.md"]
        #expect(VaultLinks.resolve("Plan", from: "Other/Today.md", among: tied) == .tied)
    }

    @Test func explicitPathSelectsThatNote() {
        #expect(VaultLinks.resolve("Work/Plan", from: "Other/Today.md", among: notes) == .note("Work/Plan.md"))
        #expect(VaultLinks.resolve("Work/Plan.md", from: "Other/Today.md", among: notes) == .note("Work/Plan.md"))
    }

    @Test func relativePathStartsAtTheReferringFolder() {
        #expect(VaultLinks.resolve("./Plan", from: "Work/Today.md", among: notes) == .note("Work/Plan.md"))
        #expect(VaultLinks.resolve("../Plan", from: "Work/Deep/Today.md", among: notes) == .note("Work/Plan.md"))
    }

    @Test func aPathThatLeavesTheVaultIsUnresolved() {
        #expect(VaultLinks.resolve("../../Plan", from: "Work/Today.md", among: notes) == .unresolved)
        #expect(VaultLinks.resolve("/Plan", from: "Work/Today.md", among: notes) == .unresolved)
        #expect(VaultLinks.resolve("/Work/Plan.md", from: "Work/Today.md", among: notes) == .unresolved)
        #expect(VaultLinks.resolve("https://example.com/Plan", from: "Work/Today.md", among: notes) == .unresolved)
        #expect(VaultLinks.resolve("", from: "Work/Today.md", among: notes) == .unresolved)
    }

    @Test func resolvedRewriteKeepsAnchorsLabelsAndCode() {
        let before = """
            ---
            owner: "[[Plan#Budget|budget]]"
            ---
            See [[Work/Plan]] and `[[Plan]]`.

            """
        let change = VaultLinks.rewritingResolved(in: before, from: "Work/Today.md", among: notes) { path in
            path == "Plan.md" ? "Plan (Imported)" : "Work Plan"
        }
        #expect(
            change.text
                == """
                ---
                owner: "[[Plan (Imported)#Budget|budget]]"
                ---
                See [[Work Plan]] and `[[Plan]]`.

                """)
    }

    @Test func aTiedLinkIsNotRewritten() {
        let before = "See [[Plan]].\n"
        let change = VaultLinks.rewritingResolved(
            in: before, from: "Other/Today.md", among: ["Work/Plan.md", "Home/Plan.md"]
        ) { _ in "Should Not Appear" }
        #expect(change.text == before)
        #expect(change.isEmpty)
    }

    @Test func twoReplacementsLeaveTheOtherBytesAlone() {
        let before = "See [[Work/Plan#Budget|budget]]\r\nand [[Meetings/Agenda]].\r\n"
        let source = before as NSString
        let first = source.range(of: "Work/Plan")
        let second = source.range(of: "Meetings/Agenda")
        let change = VaultLinks.rewriting(
            [(first, "Work/Plan (Meetings)"), (second, "Meetings/Agenda (Imported)")], in: before)
        let expected = "See [[Work/Plan (Meetings)#Budget|budget]]\r\nand [[Meetings/Agenda (Imported)]].\r\n"
        #expect(change.text == expected)
        #expect(Array(change.text.utf8) == Array(expected.utf8))
        let outside = change.text.replacingOccurrences(of: "Work/Plan (Meetings)", with: "Work/Plan")
            .replacingOccurrences(of: "Meetings/Agenda (Imported)", with: "Meetings/Agenda")
        #expect(outside == before)
    }
}
