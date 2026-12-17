import AppKit
import ApplicationServices
import HaloData
import HaloUI
import Testing

@testable import Halo

#if DEBUG
    @Suite(.enabled(if: AXIsProcessTrusted()), .serialized) @MainActor struct GraphTransientWithdrawalTests {
        enum Panel: Sendable { case rename, dates }

        @Test(.timeLimit(.minutes(1))) func peopleTrashWithdrawsNamesAndConfirmationBeforeErasure() async throws {
            let fixture = try await LibraryTestStore()
            defer { fixture.remove() }
            let store = fixture.store
            let at = Date()
            let name = "Taylor Example"
            let person = try await store.createGraphIdentity(kind: .person, displayName: name, at: at).identity
            let edit = try await store.trashGraphIdentity(id: person.id, expectedRevision: person.revision, at: at)
            let note = try await store.createNote(title: "Archived note", body: "", at: at)
            _ = try await store.trashNote(id: note, at: at)
            let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.people]))
            let model = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
            await model.storeOpened()
            let controller = MainWindowController(model: model, graphStore: store)
            model.state.select(.section(.trash))
            let owner = controller.window
            defer { owner.close() }
            let identifier = "graph-trash-\(UUID())"
            owner.setAccessibilityIdentifier(identifier)
            NSApp.activate()
            owner.makeKeyAndOrderFront(nil)
            func showsName() -> Bool {
                AXFrames.read(windowIdentifier: identifier).contains { $0.label.contains(name) }
            }
            try await waitUntil { showsName() }
            let row = try #require(model.state.trashRows.first { $0.itemID == person.id })
            model.state.selection = [row.id]
            model.state.alert = .deleteGraphIdentityNow(rowID: row.id)

            let (withdrawals, entered) = AsyncStream<Void>.makeStream()
            let (releases, resume) = AsyncStream<Void>.makeStream()
            await store.setGraphWithdrawalProbeForTesting {
                entered.yield()
                for await _ in releases {}
            }
            let removal = Task {
                try await store.deleteGraphIdentityNow(id: person.id, expectedRevision: edit.identity.revision)
            }
            defer { resume.finish() }
            var withdrawal = withdrawals.makeAsyncIterator()
            try #require(await withdrawal.next() != nil)
            #expect(store.graphPresentationFence.presentationID == nil)
            #expect(model.state.trashRows.map(\.itemID) == [note])
            #expect(model.state.selection.isEmpty)
            #expect(model.state.alert == nil)
            #expect(!showsName())
            resume.finish()
            try await removal.value
            await store.setGraphWithdrawalProbeForTesting(nil)
            try await waitUntil { model.state.trashRows.map(\.itemID) == [note] }
            try await waitUntil {
                AXFrames.read(windowIdentifier: identifier).contains { $0.label.contains("Archived note") }
            }
            #expect(!showsName())
        }

        @Test(.timeLimit(.minutes(1)), arguments: [Panel.rename, .dates])
        func trashWithdrawsTransientBeforeWrite(_ panel: Panel) async throws {
            let fixture = try await LibraryTestStore()
            defer { fixture.remove() }
            let store = fixture.store
            await store.setNoteIndexer(NoteIndexAdapter())
            let date = Date.now
            let identity = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: date).identity
            let note = try await store.createNote(title: "Journal", body: "Entry", at: date)
            let registry = LibrarySectionRegistry(
                shipped: LibrarySectionRegistry.shipping.shipped.union([.people, .graph]))
            let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
            let initial = DateInterval(start: date.addingTimeInterval(-3600), end: date)
            library.state.lens.range = nil
            await library.storeOpened()
            let controller = MainWindowController(model: library, graphStore: store)
            library.state.select(.section(panel == .rename ? .people : .graph))
            if panel == .rename { library.state.open(.graphIdentity(identity.id)) }
            let owner = controller.window
            defer { owner.close() }
            let identifier = "graph-owner-\(UUID())"
            let childID = "graph-transient-\(UUID())"
            owner.setAccessibilityIdentifier(identifier)
            NSApp.activate()
            owner.makeKeyAndOrderFront(nil)

            func node(_ label: String) async throws -> AXUIElement {
                func find() -> AXUIElement? {
                    for id in [identifier, childID] {
                        if let node = AXFrames.read(windowIdentifier: id).first(where: {
                            $0.label == label && !$0.frame.isEmpty
                        }) {
                            return node.element
                        }
                    }
                    return nil
                }
                try await waitUntil { find() != nil }
                return try #require(find())
            }

            func enabled(_ element: AXUIElement) -> Bool {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) == .success else {
                    return false
                }
                return (value as? NSNumber)?.boolValue == true
            }

            func press(_ label: String) async throws {
                let button = try await node(label)
                try #require(AXUIElementPerformAction(button, kAXPressAction as CFString) == .success)
            }

            try await press(panel == .rename ? "Rename…" : "Graph dates")
            func transient() -> NSWindow? {
                NSApp.windows.first { window in
                    guard window !== owner, window.isVisible, let view = window.contentView else { return false }
                    return allViews(in: view).contains { $0 is GraphTransientAnchor }
                }
            }
            try await waitUntil { transient() != nil }
            let child = try #require(transient())
            child.setAccessibilityIdentifier(childID)
            if panel == .rename {
                try #require(child.sheetParent === owner)
                try await waitUntil { (child.firstResponder as? NSTextView)?.string == "Taylor" }
                let field = try #require(child.firstResponder as? NSTextView)
                field.selectAll(nil)
                field.insertText("Morgan", replacementRange: field.selectedRange())
                try #require(field.string == "Morgan")
            } else {
                // Keep the open popover's All time draft stale while the shared Lens narrows.
                try #require(library.state.lens.range == nil)
                _ = try await node("All time")
                library.state.lens.range = initial
                try await waitUntil { library.state.effectiveLens.range == initial }
                let nodes = AXFrames.read(windowIdentifier: childID) + AXFrames.read(windowIdentifier: identifier)
                try #require(!nodes.contains { $0.label == "From" || $0.label == "Until" })
            }
            let action = try await node(panel == .rename ? "Save" : "Apply")
            try #require(enabled(action))
            try #require(child.isVisible)
            let (withdrawals, entered) = AsyncStream<Void>.makeStream()
            let (releases, resume) = AsyncStream<Void>.makeStream()
            await store.setGraphWithdrawalProbeForTesting {
                entered.yield()
                for await _ in releases {}
            }
            let removal = Task { try await store.trashNote(id: note, at: date.addingTimeInterval(60)) }
            defer { resume.finish() }
            var withdrawal = withdrawals.makeAsyncIterator()
            try #require(await withdrawal.next() != nil)
            #expect(store.graphPresentationFence.presentationID == nil)
            #expect(owner.isVisible)
            #expect(!child.isVisible)
            #expect(child.sheetParent == nil)
            _ = AXUIElementPerformAction(action, kAXPressAction as CFString)
            await Task.yield()
            #expect(library.state.lens.range == (panel == .dates ? initial : nil))
            resume.finish()
            _ = try await removal.value
            await store.setGraphWithdrawalProbeForTesting(nil)
            let updates = try await store.observeOwnerGraphIdentity(id: identity.id)
            var observer = updates.makeAsyncIterator()
            #expect(try await observer.next() == .some(identity))
            #expect(library.state.lens.range == (panel == .dates ? initial : nil))
            #expect(owner.isVisible)
        }
    }
#endif
