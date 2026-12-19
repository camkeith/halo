import AppKit
import ApplicationServices
import HaloCore
import HaloData
import HaloUI
import Testing

@testable import Halo

#if DEBUG
    @Suite(.enabled(if: AXIsProcessTrusted()), .serialized) @MainActor struct GraphTransientWithdrawalTests {
        enum Panel: Sendable { case rename, alias, aliasUndo, dates }

        @Test(.timeLimit(.minutes(1)), arguments: [GraphWorkplaceAction.end, .remove])
        func workplaceSheetCommitsTheSelectedAction(_ action: GraphWorkplaceAction) async throws {
            let fixture = try await LibraryTestStore()
            defer { fixture.remove() }
            let store = fixture.store
            let now = Date()
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Taylor", at: now).identity
            let company = try await store.createGraphIdentity(kind: .company, displayName: "Fir", at: now).identity
            let registry = LibrarySectionRegistry(shipped: LibrarySectionRegistry.shipping.shipped.union([.people]))
            let library = LibraryWindowModel(store: store, registry: registry, defaults: LibraryTestStore.defaults())
            let calendar = library.state.calendar
            let start = try #require(calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: now)))
            let edit = try await store.createWorksAt(
                person: person, company: company,
                start: .init(instant: start, zone: calendar.timeZone.identifier, precision: .day), at: now)
            await library.storeOpened()
            let controller = MainWindowController(model: library, graphStore: store)
            library.state.select(.section(.people))
            library.state.open(.graphIdentity(person.id))
            let owner = controller.window
            defer { owner.close() }
            let identifier = "graph-end-\(UUID())"
            let childID = "graph-end-sheet-\(UUID())"
            owner.setAccessibilityIdentifier(identifier)
            NSApp.activate()
            owner.makeKeyAndOrderFront(nil)

            func button(_ label: String, in ids: [String]) -> AXUIElement? {
                for id in ids {
                    if let match = AXFrames.read(windowIdentifier: id).first(where: {
                        $0.role == "AXButton" && $0.label == label && !$0.frame.isEmpty
                    }) {
                        return match.element
                    }
                }
                return nil
            }

            let actionLabel = "\(action.title)…"
            try await waitUntil { button(actionLabel, in: [identifier]) != nil }
            let open = try #require(button(actionLabel, in: [identifier]))
            // The sheet captures Date() when mounted. Bracket that instant in case midnight passes.
            let before = calendar.startOfDay(for: Date())
            try #require(AXUIElementPerformAction(open, kAXPressAction as CFString) == .success)
            try await waitUntil { owner.attachedSheet?.isVisible == true }
            let sheet = try #require(owner.attachedSheet)
            try #require(sheet.sheetParent === owner)
            sheet.setAccessibilityIdentifier(childID)
            try await waitUntil { button(action.title, in: [childID, identifier]) != nil }
            let confirm = try #require(button(action.title, in: [childID, identifier]))
            let after = calendar.startOfDay(for: Date())
            try #require(AXUIElementPerformAction(confirm, kAXPressAction as CFString) == .success)
            let completionLabel =
                action == .end
                ? "Ended"
                : "Nothing links here yet. Notes and finished meetings that use this name appear with their dates."
            try await waitUntil {
                owner.attachedSheet == nil
                    && AXFrames.read(windowIdentifier: identifier).contains {
                        $0.label.contains(completionLabel)
                    }
            }
            #expect(button(actionLabel, in: [identifier]) == nil)
            let scope = GraphOwnerTimelineModel.scope
            let rows = try await store.graphViewProjection(scope: scope, time: .during(nil)).rows
            switch action {
            case .end:
                let row = try #require(rows.first { $0.id == edit.relationship.id })
                #expect(row.status == .ended)
                #expect(
                    row.time == .interval(start: start, end: before) || row.time == .interval(start: start, end: after))
                #expect(
                    try await store.workplaceTarget(
                        evidenceID: row.evidenceID, scope: scope, time: .during(nil), action: .end) == nil)
            case .remove:
                #expect(rows.isEmpty)
            }
        }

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

        @Test(.timeLimit(.minutes(1)), arguments: [Panel.rename, .alias, .aliasUndo, .dates])
        func ownerTransientActionsAndWithdrawal(_ panel: Panel) async throws {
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
            library.state.select(.section(panel != .dates ? .people : .graph))
            if panel != .dates { library.state.open(.graphIdentity(identity.id)) }
            let owner = controller.window
            defer { owner.close() }
            let identifier = "graph-owner-\(UUID())"
            let childID = "graph-transient-\(UUID())"
            owner.setAccessibilityIdentifier(identifier)
            NSApp.activate()
            owner.makeKeyAndOrderFront(nil)

            func node(_ label: String, mustBeEnabled: Bool = false) async throws -> AXUIElement {
                func find() -> AXUIElement? {
                    for id in [identifier, childID] {
                        if let node = AXFrames.read(windowIdentifier: id).first(where: {
                            $0.label == label && !$0.frame.isEmpty && (!mustBeEnabled || enabled($0.element))
                        }) {
                            return node.element
                        }
                    }
                    return nil
                }
                try await waitUntil { find() != nil }
                let result = find()
                let labels =
                    result == nil
                    ? (AXFrames.read(windowIdentifier: identifier) + AXFrames.read(windowIdentifier: childID))
                        .map(\.label).filter { !$0.isEmpty } : []
                return try #require(result, "Expected \(label). Available labels: \(labels)")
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

            let addingAlias = panel == .alias || panel == .aliasUndo
            try await press(addingAlias ? "Add Name…" : (panel == .rename ? "Rename…" : "Graph dates"))
            func transient() -> NSWindow? {
                NSApp.windows.first { window in
                    guard window !== owner, window.isVisible, let view = window.contentView else { return false }
                    return allViews(in: view).contains { $0 is GraphTransientAnchor }
                }
            }
            try await waitUntil { transient() != nil }
            let child = try #require(transient())
            child.setAccessibilityIdentifier(childID)
            if panel != .dates {
                try #require(child.sheetParent === owner)
                try await waitUntil {
                    (child.firstResponder as? NSTextView)?.string == (addingAlias ? "" : "Taylor")
                }
                let field = try #require(child.firstResponder as? NSTextView)
                field.selectAll(nil)
                for character in "Morgan" {
                    child.sendEvent(Key.character(String(character)).event(in: child))
                }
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
            let action = try await node(panel != .dates ? "Save" : "Apply", mustBeEnabled: true)
            try #require(enabled(action))
            try #require(child.isVisible)
            if panel == .aliasUndo {
                let scope = GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true)
                func aliases() async throws -> [String] {
                    try await store.graphAliases(for: [identity.id], scope: scope, time: .during(nil)).map(\.spelling)
                }
                let undo = try #require(owner.undoManager)
                // Hosted AX presses do not dispatch separate AppKit events. Give each press its own group.
                undo.groupsByEvent = false
                func pressInUndoGroup(_ label: String, actionName: String) async throws {
                    undo.beginUndoGrouping()
                    defer { undo.endUndoGrouping() }
                    try await press(label)
                    try await waitUntil { undo.undoActionName == actionName }
                }
                try await pressInUndoGroup("Save", actionName: "Add Name")
                try await waitUntil { !child.isVisible }
                try #require(try await aliases() == ["Morgan"], "Saving through the sheet must commit the alias")
                try await pressInUndoGroup("Remove the name Morgan", actionName: "Remove Name")
                try #require(try await aliases().isEmpty, "The Remove action must erase the current alias")
                undo.undo()
                try await waitUntil { (try? await aliases()) == ["Morgan"] }
                _ = try await node("Remove the name Morgan")
                try await waitUntil { undo.undoActionName == "Add Name" }
                undo.undo()
                try await waitUntil {
                    let nodes = AXFrames.read(windowIdentifier: identifier)
                    return nodes.contains { $0.label == "Add Name…" }
                        && !nodes.contains { $0.label == "Remove the name Morgan" }
                        && undo.redoActionName == "Add Name"
                }
                #expect(try await aliases().isEmpty)
                return
            }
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
            let aliases = try await store.graphAliases(
                for: [identity.id],
                scope: GraphEvidenceScope(notes: .only([]), meetings: .only([]), ownerIdentities: true),
                time: .during(nil))
            #expect(aliases.isEmpty)
            #expect(library.state.lens.range == (panel == .dates ? initial : nil))
            #expect(owner.isVisible)
        }
    }
#endif
