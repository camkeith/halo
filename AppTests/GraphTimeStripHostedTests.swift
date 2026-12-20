import AppKit
import ApplicationServices
import HaloData
import HaloUI
import Testing

@testable import Halo

@Suite(.enabled(if: AXIsProcessTrusted()), .serialized) @MainActor struct GraphTimeStripHostedTests {
    @Test func adjustingTheGraphDockPreviewsUntilApply() async throws {
        let fixture = try await LibraryTestStore()
        defer { fixture.remove() }
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func date(_ day: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 15, minute: 7)))
        }
        let initial = try DateInterval(start: date(6), end: date(7))
        let expected = try DateInterval(start: initial.start, end: date(8))
        _ = try await store.createNote(title: "Plan", body: "Outline", at: initial.start)
        _ = try await store.createNote(title: "Journal", body: "[[Plan]]", at: initial.start)

        let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.graph]))
        let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
        library.state.calendar = calendar
        library.state.lens.range = initial
        await library.storeOpened()
        let controller = MainWindowController(model: library, graphStore: store)
        library.state.select(.section(.graph))
        let window = controller.window
        defer { window.close() }
        let identifier = "graph-time-strip-\(UUID())"
        window.setAccessibilityIdentifier(identifier)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)

        func node(_ label: String) async throws -> AXUIElement {
            func find() -> AXUIElement? {
                AXFrames.read(windowIdentifier: identifier).first { $0.label == label && !$0.frame.isEmpty }?.element
            }
            try await waitUntil { find() != nil }
            return try #require(find())
        }

        func perform(_ action: String, on label: String) async throws {
            let element = try await node(label)
            try #require(AXUIElementPerformAction(element, action as CFString) == .success)
        }

        try await perform(kAXIncrementAction, on: "End")
        _ = try await node("Cancel")
        #expect(library.state.lens.range == initial)
        try await perform(kAXPressAction, on: "Cancel")
        #expect(library.state.lens.range == initial)

        try await perform(kAXIncrementAction, on: "End")
        try await perform(kAXPressAction, on: "Apply")
        try await waitUntil { library.state.lens.range == expected }
        #expect(library.state.lens.range == expected)
    }
}
