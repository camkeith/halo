import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The Add a Model sheet in a window: what its keys and buttons do (add-model-browser D11, D12).
@Suite(.serialized) @MainActor struct AddModelSheetTests {
    private final class Log {
        var calls: [String] = []
    }

    // Takes key equivalents without ordering a test window onscreen.
    private final class TestWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private func host(_ input: AddModelInput, _ log: Log) -> NSWindow {
        let actions = AddModelActions(
            isRepository: { $0.contains("/") },
            submit: { log.calls.append("submit \($0)") }, showPopular: { log.calls.append("popular") },
            more: { log.calls.append("more") }, choose: { log.calls.append("choose \($0)") },
            back: { log.calls.append("back") }, download: { log.calls.append("download") },
            showListed: { log.calls.append("show") }, close: { log.calls.append("close") })
        let window = TestWindow(
            contentViewController: NSHostingController(
                rootView: AddModelSheet(state: AddModelViewState.make(input), actions: actions)))
        window.isReleasedWhenClosed = false
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    private func press(_ characters: String, keyCode: UInt16, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        _ = window.performKeyEquivalent(with: event)
    }

    private func settle(_ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func withAccessibility(_ body: () throws -> Void) rethrows {
        let app = NSApplication.shared
        app.setValue(true, forKey: "accessibilityEnabled")
        app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer {
            app.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false))
            app.setValue(false, forKey: "accessibilityEnabled")
        }
        try body()
    }

    /// Every element in reading order: its role, the name it goes by, and everything it says.
    private func elements(in window: NSWindow) -> [(role: String, label: String, words: [String], object: NSObject)] {
        window.contentView?.layoutSubtreeIfNeeded()
        var found: [(String, String, [String], NSObject)] = []
        func walk(_ element: NSObject, _ depth: Int) {
            func attribute(_ name: String) -> Any? {
                let selector = NSSelectorFromString(name)
                return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
            }
            let role = attribute("accessibilityRole") as? String ?? ""
            let words = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
                .compactMap { attribute($0) as? String }.filter { !$0.isEmpty }
            if let label = words.first { found.append((role, label, words, element)) }
            guard depth < 40 else { return }
            for case let child as NSObject in attribute("accessibilityChildren") as? [Any] ?? [] {
                walk(child, depth + 1)
            }
        }
        if let content = window.contentView { walk(content, 0) }
        return found
    }

    private func buttons(in window: NSWindow) -> [String] {
        elements(in: window).filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.label)
    }

    private func click(_ label: String, in window: NSWindow) throws {
        let button = try #require(
            elements(in: window).first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label })
        _ = button.object.perform(NSSelectorFromString("accessibilityPerformPress"))
    }

    // MARK: Keys

    @Test func openingTheSheetDoesNothing() async throws {
        let log = Log()
        let window = host(AddModelInput(), log)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.calls.isEmpty)
        // An empty field has nothing to search for.
        try press("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.calls.isEmpty)
    }

    @Test func returnUsesTheVisibleMainButton() async throws {
        let log = Log()
        let finding = host(AddModelInput(typed: "qwen"), log)
        defer { finding.close() }
        try press("\r", keyCode: 36, in: finding)
        try await settle { !log.calls.isEmpty }
        #expect(log.calls == ["submit qwen"])

        log.calls = []
        let reviewing = host(AddModelInput(typed: "a/b", review: Self.review(.fits)), log)
        defer { reviewing.close() }
        try press("\r", keyCode: 36, in: reviewing)
        try await settle { !log.calls.isEmpty }
        #expect(log.calls == ["download"])
    }

    /// A model that is too large has no main button, so Return starts nothing.
    @Test func returnNeverDownloadsAModelThatIsTooLarge() async throws {
        let log = Log()
        let window = host(AddModelInput(review: Self.review(.tooLarge(budgetBytes: 1))), log)
        defer { window.close() }
        try press("\r", keyCode: 36, in: window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.calls.isEmpty)
        withAccessibility { #expect(buttons(in: window) == ["Back", "Cancel"]) }
    }

    @Test(arguments: [false, true]) func escapeCloses(reviewing: Bool) async throws {
        let log = Log()
        let window = host(AddModelInput(typed: "a/b", review: reviewing ? Self.review(.fits) : nil), log)
        defer { window.close() }
        try press("\u{1B}", keyCode: 53, in: window)
        try await settle { !log.calls.isEmpty }
        #expect(log.calls == ["close"])
    }

    // MARK: Buttons, in the order VoiceOver and Tab meet them

    @Test func theFindPageReadsFromTheFieldToTheResults() throws {
        let log = Log()
        let window = host(
            AddModelInput(
                typed: "qwen",
                results: .init(
                    query: "qwen",
                    rows: [
                        .init(repository: "example-labs/One", downloads: 2),
                        .init(repository: "example-labs/Two", downloads: 0, isListed: true),
                    ], hasMore: true)), log)
        defer { window.close() }
        try withAccessibility {
            #expect(
                buttons(in: window) == [
                    "Search", "Show Popular", "example-labs/One, 2 downloads last month",
                    "example-labs/Two, In your list", "More", "Cancel",
                ])
            try click("example-labs/One, 2 downloads last month", in: window)
            try click("More", in: window)
            try click("Show Popular", in: window)
            #expect(log.calls == ["choose example-labs/One", "more", "popular"])
            let labels = elements(in: window).map(\.label)
            #expect(labels.contains("Search and Review leave this Mac: huggingface.co."))
        }
    }

    /// The button says which of the two it does before it is pressed.
    @Test func aModelsNameIsReviewedAndAnythingElseSearched() throws {
        let log = Log()
        try withAccessibility {
            for (typed, title) in [("example-labs/One", "Review"), ("one", "Search")] {
                let window = host(AddModelInput(typed: typed), log)
                defer { window.close() }
                #expect(buttons(in: window).first == title)
                try click(title, in: window)
            }
            #expect(log.calls == ["submit example-labs/One", "submit one"])
        }
    }

    @Test func theReviewReadsItsFactsAndTheWholeCommit() throws {
        let log = Log()
        let window = host(AddModelInput(review: Self.review(.fits)), log)
        defer { window.close() }
        try withAccessibility {
            let words = elements(in: window).flatMap(\.words)
            let commit = String(repeating: "ab", count: 20)
            #expect(words.contains("example-labs/Example-9B-4bit"))
            #expect(words.contains { $0.contains(commit) }, "VoiceOver reads \(words)")
            #expect(words.contains("Downloads leave this Mac: huggingface.co and its download network."))
            #expect(buttons(in: window) == ["Back", "Cancel", "Download"])
            try click("Back", in: window)
            try click("Download", in: window)
            #expect(log.calls == ["back", "download"])
        }
    }

    @Test func aListedModelCanBeShown() throws {
        let log = Log()
        let window = host(
            AddModelInput(typed: "a/b", problem: .alreadyAdded(name: "b"), canShowListed: true), log)
        defer { window.close() }
        try withAccessibility {
            try click("Show It", in: window)
            #expect(log.calls == ["show"])
        }
    }

    private static func review(_ fit: AddModelInput.Fit) -> AddModelInput.Review {
        .init(
            repository: "example-labs/Example-9B-4bit", revision: String(repeating: "ab", count: 20),
            license: "apache-2.0", downloadBytes: 4_600_000_000, memoryBytes: 9_800_000_000, fit: fit,
            speed: .estimate(4.2))
    }
}
