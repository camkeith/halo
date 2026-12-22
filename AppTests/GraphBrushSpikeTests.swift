import AppKit
import HaloCore
import HaloModels
import Synchronization
import Testing

@testable import Halo
@testable import HaloData
@testable import HaloUI

/// The time brush in the Graph without a display (add-graph-view 1.4, D3): each step is answered from memory and shows
/// what the commit will show, a cancel restores the picture exactly, and the keyboard and the pointer end in the same
/// single commit. A real trackpad on a real window is a separate, open check.
@Suite(.timeLimit(.minutes(1))) @MainActor struct GraphBrushSpikeTests {
    private let scope = GraphEvidenceScope(notes: .all, meetings: .all)

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private static func day(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day))!
    }

    /// The clocks go forward on the second day of the range.
    private static let committed = DateInterval(start: day(7), end: day(15))

    private final class Pages: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    /// One note for each day from 5 to 16 March whose link to Plan holds for a day and a half.
    private func library() async throws -> LibraryTestStore {
        let fixture = try await LibraryTestStore()
        let store = fixture.store
        await store.setNoteIndexer(NoteIndexAdapter())
        _ = try await store.createNote(title: "Plan", body: "Outline", at: Self.day(1))
        for day in 5...16 {
            let time = Self.day(day).addingTimeInterval(9 * 3_600)
            let id = try await store.createNote(title: "Day \(day)", body: "[[Plan]]", at: time)
            try await store.commitNote(
                id: id, title: "Day \(day)", body: "Done", author: .owner, at: time.addingTimeInterval(36 * 3_600))
        }
        return fixture
    }

    private func edges(_ snapshot: GraphSnapshot, _ mask: GraphSnapshot.Visibility? = nil) -> Set<String> {
        Set(snapshot.edges.indices.filter { mask?.edges[$0] ?? true }.map { snapshot.edges[$0].id })
    }

    @Test func eachStepIsAnsweredFromMemoryAndMatchesTheCommit() async throws {
        let fixture = try await library()
        defer { fixture.remove() }
        let pages = Pages()
        let reader = GraphStore(store: fixture.store, wait: { pages.add() })
        let snapshot = try await reader.load(scope: scope, time: .during(Self.committed))
        let read = pages.value
        var commits: [DateInterval] = []
        var strip = GraphTimeStrip(
            mode: .during,
            brush: TimeStripBrush(selection: Self.committed, calendar: Self.calendar) { commits.append($0) })
        strip.brush.beginDrag(.end)
        var pictures = Set<Set<String>>()
        for days in [0, -1, -3, -6, -5, -2] {
            strip.brush.previewDrag(by: days)
            let filter = strip.canvasFilter(committedRange: Self.committed)
            #expect(snapshot.canPreview(filter))
            let shown = edges(snapshot, snapshot.preview(filter))
            pictures.insert(shown)
            let exact = try await GraphStore(store: fixture.store, reusesRange: false).load(scope: scope, time: filter)
            #expect(shown == edges(exact))
            // The list and Connections stay on the committed dates while the canvas previews.
            #expect(strip.committedFilter(committedRange: Self.committed) == .during(Self.committed))
        }
        #expect(pictures.count > 3)
        #expect(pages.value == read && commits.isEmpty)
        strip.brush.finishDrag()
        strip.brush.finishDrag()
        #expect(commits == [DateInterval(start: Self.day(7), end: Self.day(13))])
    }

    @Test func cancelRestoresThePictureExactly() async throws {
        let fixture = try await library()
        defer { fixture.remove() }
        let snapshot = try await GraphStore(store: fixture.store).load(scope: scope, time: .during(Self.committed))
        let whole = snapshot.preview(.during(Self.committed))
        #expect(whole.edges.allSatisfy { $0 } && whole.nodes.allSatisfy { $0 })
        var commits = 0
        var strip = GraphTimeStrip(
            mode: .during,
            brush: TimeStripBrush(selection: Self.committed, calendar: Self.calendar) { _ in commits += 1 })
        for handle in [TimeStripBrush.Handle.start, .end, .window] {
            strip.brush.beginDrag(handle)
            strip.brush.previewDrag(by: handle == .start ? 4 : -4)
            #expect(strip.isPreviewing)
            #expect(snapshot.preview(strip.canvasFilter(committedRange: Self.committed)) != whole)
            strip.brush.cancel()
            // The release that follows Escape must not commit the abandoned range.
            strip.brush.finishDrag()
            strip.brush.applyKeyboard()
            #expect(!strip.isPreviewing && strip.brush.selection == Self.committed)
            #expect(snapshot.preview(strip.canvasFilter(committedRange: Self.committed)) == whole)
        }
        #expect(commits == 0)
    }

    @Test func theKeyboardEndsWhereThePointerDoes() async throws {
        let fixture = try await library()
        defer { fixture.remove() }
        let snapshot = try await GraphStore(store: fixture.store).load(scope: scope, time: .during(Self.committed))
        for handle in [TimeStripBrush.Handle.start, .end, .window] { compare(handle, in: snapshot) }
    }

    private func compare(_ handle: TimeStripBrush.Handle, in snapshot: GraphSnapshot) {
        var dragged: [DateInterval] = []
        var typed: [DateInterval] = []
        var pointer = GraphTimeStrip(
            mode: .during,
            brush: TimeStripBrush(selection: Self.committed, calendar: Self.calendar) { dragged.append($0) })
        var keyboard = GraphTimeStrip(
            mode: .during,
            brush: TimeStripBrush(selection: Self.committed, calendar: Self.calendar) { typed.append($0) })
        let direction = handle == .start ? 1 : -1
        pointer.brush.beginDrag(handle)
        for step in 1...3 {
            pointer.brush.previewDrag(by: step * direction)
            keyboard.brush.nudge(handle, by: direction)
            #expect(pointer.brush.displayed == keyboard.brush.displayed)
            #expect(
                snapshot.preview(pointer.canvasFilter(committedRange: Self.committed))
                    == snapshot.preview(keyboard.canvasFilter(committedRange: Self.committed)))
        }
        pointer.brush.finishDrag()
        keyboard.brush.applyKeyboard()
        #expect(dragged.count == 1 && dragged == typed)
    }

    #if DEBUG
        /// The canvas asks for its next frame in the same turn of the run loop as the preview, and drops the old hit map
        /// at once, so a click cannot open an item the preview already hides.
        @Test(.enabled(if: GraphCanvasRenderer.isAvailable))
        func aPreviewAsksForTheNextFrameAtOnce() async throws {
            let fixture = try await library()
            defer { fixture.remove() }
            let pages = Pages()
            let reader = GraphStore(store: fixture.store, wait: { pages.add() })
            let snapshot = try await reader.load(scope: scope, time: .during(Self.committed))
            let scene = try await GraphCanvasScene.build(
                snapshot: snapshot, calendar: Self.calendar, presentationID: UUID())
            let view = GraphCanvasView(
                renderer: try await GraphCanvasRenderer(scene: scene, snapshot: snapshot),
                admission: GraphCanvasAdmission(gate: NotesWorkGate(), resources: BrushResources()),
                isCurrent: { true }, select: { _ in }, failed: { Issue.record("The Graph canvas failed to draw") })
            view.drawsFrames = false
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            window.layoutIfNeeded()
            defer {
                view.retire()
                window.close()
            }
            view.presentForTesting()
            let read = pages.value
            let before = try #require(view.viewport)
            #expect(!view.wantsFrame && before.hit(at: before.point(at: 0)) == 0)

            view.update(
                selectedID: nil, preview: .during(DateInterval(start: Self.day(7), end: Self.day(9))))
            #expect(view.wantsFrame && view.viewport == nil)
            #expect(!view.acceptsFirstResponder)
            view.update(selectedID: nil)
            view.presentForTesting()
            let after = try #require(view.viewport)
            #expect(after.camera == before.camera)
            #expect(scene.nodes.indices.allSatisfy { after.point(at: $0) == before.point(at: $0) })
            #expect(pages.value == read)
        }
    #endif
}

#if DEBUG
    @MainActor private final class BrushResources: LanguageModelInstalls {
        var readiness: [ModelSpec.ID: ModelReadiness] { [:] }
        var isGuardHeld: Bool { false }
        func register(_ specs: [ModelSpec]) {}
        func guardChanges() -> AsyncStream<Bool> { AsyncStream { _ in } }
    }
#endif
