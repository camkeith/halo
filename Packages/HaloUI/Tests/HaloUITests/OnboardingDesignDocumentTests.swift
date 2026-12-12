import Foundation
import Testing

@Suite struct OnboardingDesignDocumentTests {
    private var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test(arguments: ["Accessibility or Device Control and Data Access", "System & App Protection Override"])
    func regimePlacesShortcutsBetweenTryItAndAnyApp(_ typingStep: String) throws {
        let design = try String(contentsOf: root.appending(path: "DESIGN.md"), encoding: .utf8)
        let onboarding = try #require(
            design.components(separatedBy: "### Onboarding and permissions\n").dropFirst().first?
                .components(separatedBy: "\n### ").first)
        #expect(onboarding.contains("\(typingStep), Try it, Shortcuts, Any app"))
    }

    @Test func synthesisListsTheShortcutsChangeWithItsDependencies() throws {
        let synthesis = try String(
            contentsOf: root.appending(path: "docs/research/00-synthesis.md"), encoding: .utf8)
        let orderedChanges = try #require(
            synthesis.components(separatedBy: "## 10. Ordered OpenSpec changes for v1\n").dropFirst().first?
                .components(separatedBy: "\n## ").first)
        let row = try #require(orderedChanges.split(separator: "\n").first { $0.hasPrefix("| 7c |") })
        let columns = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        try #require(columns.count == 5)
        #expect(columns[1] == "`add-onboarding-shortcuts`")
        #expect(columns[2].contains("`add-command-mode`"))
        #expect(columns[3] == "6, 7, 7b, 8")
        #expect(columns[4] == "none")
    }

    @Test func synthesisPlacesTheShortcutTestAndPracticeInTheShortcutsStep() throws {
        let synthesis = try String(
            contentsOf: root.appending(path: "docs/research/00-synthesis.md"), encoding: .utf8)
        let onboarding = try #require(
            synthesis.components(separatedBy: "### 4.10 Privacy, onboarding, notes\n").dropFirst().first?
                .components(separatedBy: "\n### ").first)
        let row = try #require(onboarding.split(separator: "\n").first { $0.hasPrefix("| Onboarding:") })
        let stance = try #require(row.split(separator: "|").last)
        #expect(stance.contains("shortcut test and practice in the Shortcuts step"))
    }
}
