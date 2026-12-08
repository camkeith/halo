import Foundation
import Testing

@Suite struct OnboardingDesignDocumentTests {
    @Test(arguments: ["Accessibility or Device Control and Data Access", "System & App Protection Override"])
    func regimePlacesShortcutsBetweenTryItAndAnyApp(_ typingStep: String) throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let design = try String(contentsOf: root.appending(path: "DESIGN.md"), encoding: .utf8)
        let onboarding = try #require(
            design.components(separatedBy: "### Onboarding and permissions\n").dropFirst().first?
                .components(separatedBy: "\n### ").first)
        #expect(onboarding.contains("\(typingStep), Try it, Shortcuts, Any app"))
    }
}
