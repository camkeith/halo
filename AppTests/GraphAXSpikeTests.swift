#if DEBUG
    import AppKit
    import Foundation
    import HaloCore
    import HaloData
    import HaloModels
    import Testing

    @testable import Halo

    /// The canvas accessibility tree without a display (add-graph-view 1.4, D5): at most 200 elements in rank order, the
    /// selected and focused items kept in, kinds as rotors, elements that survive a resize, and retained actions that do
    /// nothing once the picture they were read from is gone. A person using VoiceOver on a real window is a separate,
    /// open check.
    @Suite(.enabled(if: GraphCanvasRenderer.isAvailable), .timeLimit(.minutes(2))) @MainActor
    struct GraphAXSpikeTests {
        private let start = Date(timeIntervalSince1970: 1_800_000_000)

        private final class Resources: LanguageModelInstalls {
            var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
            var isGuardHeld: Bool { false }
            func register(_ specs: [ModelSpec]) {}
            func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
        }

        /// What the canvas asked its page to do.
        @MainActor private final class Page {
            var current = true
            var chosen: String?
            var pins: [String] = []
        }

        @MainActor private struct Canvas {
            let fixture: LibraryTestStore
            let view: GraphCanvasView
            let window: NSWindow
            let scene: GraphCanvasScene
            let ranked: [Int]
            let gate: NotesWorkGate
            let page: Page

            func close() {
                view.retire()
                window.close()
                fixture.remove()
            }

            var children: [NSAccessibilityElement] {
                view.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            }

            var exposed: [Int] {
                children.compactMap { element in
                    let identifier: String? = element.accessibilityIdentifier()
                    return identifier?.split(separator: ".").last.flatMap { Int($0) }
                }
            }
        }

        /// `notes` entries that all link to the first one, and Jon Rivera who works at Northwind.
        private func makeCanvas(notes: Int) async throws -> Canvas {
            let fixture = try await LibraryTestStore()
            let store = fixture.store
            await store.setNoteIndexer(NoteIndexAdapter())
            for index in 0..<notes {
                _ = try await store.createNote(
                    title: "Entry \(index)", body: index == 0 ? "Outline" : "[[Entry 0]]", at: start)
            }
            let person = try await store.createGraphIdentity(kind: .person, displayName: "Jon Rivera", at: start)
                .identity
            let company = try await store.createGraphIdentity(kind: .company, displayName: "Northwind", at: start)
                .identity
            _ = try await store.createWorksAt(
                person: person, company: company, start: .init(instant: start, zone: "UTC", precision: .instant),
                at: start)
            let snapshot = try await GraphStore(store: store).load(
                scope: GraphOwnerTimelineModel.scope, time: .during(nil))
            // Web has no rows, so every item is drawn and only the accessibility limit applies.
            let scene = try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: .current, presentationID: UUID(), layout: .web,
                hubIDs: snapshot.hubIDs)
            let renderer = try await GraphCanvasRenderer(scene: scene, snapshot: snapshot)
            let gate = NotesWorkGate()
            let page = Page()
            let view = GraphCanvasView(
                renderer: renderer, admission: GraphCanvasAdmission(gate: gate, resources: Resources()),
                isCurrent: { page.current }, select: { page.chosen = $0 },
                failed: { Issue.record("The Graph canvas failed to draw") },
                commitWebPin: { node, _ in
                    page.pins.append(node)
                    return true
                })
            view.drawsFrames = false
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 900, height: 640), styleMask: [.titled, .resizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.layoutIfNeeded()
            view.presentForTesting()
            return Canvas(
                fixture: fixture, view: view, window: window, scene: scene, ranked: renderer.ranked, gate: gate,
                page: page)
        }

        @Test func exposesTwoHundredInRankOrderAndKeepsTheSelectedAndFocusedItems() async throws {
            let canvas = try await makeCanvas(notes: 205)
            defer { canvas.close() }
            let (view, scene, ranked) = (canvas.view, canvas.scene, canvas.ranked)
            #expect(scene.nodes.count == 207)
            #expect(canvas.exposed == Array(ranked.prefix(200)))
            #expect(scene.nodes[ranked[0]].title == "Entry 0")
            #expect(canvas.children[0].accessibilityLabel() == "Entry 0, Note")
            #expect(view.accessibilityHelp()?.hasPrefix("Showing 200 of 207 items.") == true)
            #expect(view.accessibilityHelp()?.hasSuffix("Choose List for all items.") == true)

            // The item came from the list or from Find, past the limit. It takes the last place, not the first.
            let far = ranked[206]
            view.update(selectedID: scene.nodes[far].id)
            view.presentForTesting()
            #expect(canvas.exposed == Array(ranked.prefix(199)) + [far])
            let selected = try #require(canvas.children.last)
            #expect(selected.isAccessibilitySelected())
            selected.setAccessibilityFocused(true)
            let other = ranked[205]
            view.update(selectedID: scene.nodes[other].id)
            view.presentForTesting()
            #expect(canvas.exposed == Array(ranked.prefix(198)) + [other, far])
            #expect(canvas.children.last === selected)
            #expect(!selected.isAccessibilitySelected())
            selected.setAccessibilityFocused(false)
            view.presentForTesting()
            #expect(!canvas.exposed.contains(far))
        }

        @Test func rotorsWalkOneKindInOrderAndEnd() async throws {
            let canvas = try await makeCanvas(notes: 6)
            defer { canvas.close() }
            let rotors = canvas.view.accessibilityCustomRotors()
            #expect(rotors.map(\.label) == ["Company", "Note", "Person"])
            for rotor in rotors {
                let wanted = canvas.children.filter { $0.accessibilityLabel()?.hasSuffix(", \(rotor.label)") == true }
                #expect(!wanted.isEmpty)
                let parameters = NSAccessibilityCustomRotor.SearchParameters()
                parameters.searchDirection = .next
                var walked: [NSAccessibilityElement] = []
                while let item = canvas.view.rotor(rotor, resultFor: parameters), walked.count <= wanted.count {
                    walked.append(try #require(item.targetElement as? NSAccessibilityElement))
                    parameters.currentItem = item
                }
                #expect(walked.count == wanted.count && zip(walked, wanted).allSatisfy { $0 === $1 })
                parameters.currentItem = nil
                parameters.searchDirection = .previous
                let last = canvas.view.rotor(rotor, resultFor: parameters)?.targetElement as? NSAccessibilityElement
                #expect(last === wanted.last)
            }
            let named = NSAccessibilityCustomRotor.SearchParameters()
            named.searchDirection = .next
            named.filterString = "entry 3"
            let notes = try #require(rotors.first { $0.label == "Note" })
            let match = canvas.view.rotor(notes, resultFor: named)?.targetElement as? NSAccessibilityElement
            #expect(match?.accessibilityLabel() == "Entry 3, Note")
        }

        @Test func elementsKeepTheirIdentityAndFollowTheItemsAfterAResize() async throws {
            let canvas = try await makeCanvas(notes: 6)
            defer { canvas.close() }
            let (view, window) = (canvas.view, canvas.window)
            let before = canvas.children
            let frames = before.map { $0.accessibilityFrame() }
            window.setContentSize(NSSize(width: 520, height: 700))
            window.layoutIfNeeded()
            // Between the resize and the next frame the old places are wrong, so nothing is offered.
            #expect(canvas.children.isEmpty)
            #expect(before[0].accessibilityLabel() == nil)
            view.presentForTesting()
            let after = canvas.children
            #expect(after.count == before.count && zip(before, after).allSatisfy { $0 === $1 })
            #expect(after.map { $0.accessibilityFrame() } != frames)
            let viewport = try #require(view.viewport)
            for (element, index) in zip(after, canvas.exposed) {
                let center = window.convertPoint(toScreen: view.convert(viewport.point(at: index), to: nil))
                #expect(element.accessibilityFrame().contains(center))
            }
        }

        @Test func retainedActionsDoNothingWithoutTheirPicture() async throws {
            let canvas = try await makeCanvas(notes: 6)
            defer { canvas.close() }
            let (view, page) = (canvas.view, canvas.page)
            let element = try #require(canvas.children.first)
            let action = try #require(element.accessibilityCustomActions()?.first)
            #expect(action.name == "Pin Position")
            #expect(element.accessibilityPerformPress())
            #expect(page.chosen == canvas.scene.nodes[canvas.ranked[0]].id)
            page.chosen = nil
            func refused(_ reason: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
                #expect(action.handler?() == false, reason, sourceLocation: sourceLocation)
                #expect(page.pins.isEmpty, reason, sourceLocation: sourceLocation)
            }

            // While the dates are being previewed the picture is provisional.
            view.update(selectedID: nil, preview: .during(DateInterval(start: start, duration: 60)))
            view.presentForTesting()
            #expect(canvas.children.isEmpty && view.accessibilityHelp() == nil)
            #expect(view.accessibilityCustomRotors().isEmpty)
            #expect(!element.accessibilityPerformPress() && element.accessibilityLabel() == nil)
            refused("during a preview")
            view.update(selectedID: nil)
            refused("before the committed picture is back")
            view.presentForTesting()

            let session = UUID()
            canvas.gate.keyDown(session)
            refused("while someone dictates")
            #expect(element.accessibilityLabel() != nil)
            canvas.gate.endFixture()

            page.current = false
            refused("after the page changed")
            #expect(!element.accessibilityPerformPress())
            page.current = true

            // The same action works again on the picture it belongs to, exactly once.
            #expect(action.handler?() == true)
            #expect(page.pins == [canvas.scene.nodes[canvas.ranked[0]].id])
            #expect(action.handler?() == false)
            page.pins = []

            view.retire()
            refused("after the canvas was retired")
            #expect(!element.accessibilityPerformPress() && element.accessibilityLabel() == nil)
            #expect(canvas.children.isEmpty && page.chosen == nil)
        }
    }
#endif
