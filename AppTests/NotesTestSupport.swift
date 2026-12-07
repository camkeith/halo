import AppKit
import Foundation
import HaloCore
import HaloData
import HaloNotes
import HaloPlatform
import HaloUI
import Synchronization

@testable import Halo

/// A temporary library with in-memory keys and HaloNotes' indexer (or `indexer`), never the real store.
struct NotesTestStore {
    let support: URL
    let root: URL
    let store: LocalStore

    init(indexer: (any NoteIndexing)? = NoteIndexAdapter()) async throws {
        support = FileManager.default.temporaryDirectory.appending(
            path: "halo-notes-\(UUID().uuidString)", directoryHint: .isDirectory)
        root = StoreLocation.root(applicationSupport: support, bundleIdentifier: "io.github.camkeith.halo.dev")
        store = LocalStore(root: root, keys: MemoryKeyStore())
        await store.setNoteIndexer(indexer)
        try await store.open()
    }

    func remove() {
        try? FileManager.default.removeItem(at: support)
    }
}

/// The parts a notes test drives: a store, settings in a throwaway defaults suite, a gate and a coordinator on a
/// test clock, an undo manager, and a window to hold editors.
@MainActor final class NotesRig {
    let files: NotesTestStore
    let defaults: UserDefaults
    let history: DictationHistorySettings
    let settings: NotesSettings
    let clock = TestClock()
    let gate: NotesWorkGate
    let coordinator: NotesCoordinator
    let window: NSWindow
    var instant: Date

    var store: LocalStore { files.store }
    var undo: UndoManager { window.undoManager! }

    init(indexer: (any NoteIndexing)? = NoteIndexAdapter(), now: Date = NotesRig.day(7, 12, 0)) async throws {
        files = try await NotesTestStore(indexer: indexer)
        let name = "io.github.camkeith.halo.notes-tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        history = DictationHistorySettings(defaults: defaults)
        settings = NotesSettings(defaults: defaults, history: history)
        gate = NotesWorkGate(clock: clock)
        instant = now
        coordinator = NotesCoordinator(
            store: files.store, settings: settings, gate: gate,
            days: DailyNoteCalendar(calendar: .current, locale: Locale(identifier: "en_US")),
            clock: clock)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Weak: a save or a close a closed window started may run after the test let the rig go.
        coordinator.now = { [weak self] in self?.instant ?? now }
        coordinator.undoManager = { [weak self] in self?.window.undoManager }
    }

    /// A local instant on December `day`, 2026.
    nonisolated static func day(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    /// Moves the rig's time forward by `seconds`.
    func tick(_ seconds: TimeInterval = 1) {
        instant = instant.addingTimeInterval(seconds)
    }

    /// A source-mode editor in the rig's window, styled, as first responder.
    func editor() -> HaloTextView {
        let view = HaloTextView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
        view.sourceStyler = SourceStyler(readingStyle: ReadingStyle(defaults: defaults))
        window.contentView = view
        window.makeFirstResponder(view)
        return view
    }

    /// Opens the note in a new editor.
    func open(_ noteID: String) async throws -> NoteSession {
        try await coordinator.open(noteID: noteID, in: editor())
    }

    func body(_ noteID: String) async throws -> String {
        try await store.noteBody(id: noteID) ?? ""
    }

    func versionCount(_ noteID: String) async throws -> Int {
        try await store.noteVersions(id: noteID).count
    }

    func close() {
        window.close()
        files.remove()
    }
}

/// An indexer that parses like HaloNotes but can be told to block inside `index`, so a test acts while a store write
/// is waiting on it. `index` runs on the store's executor, never the main thread.
final class BlockingIndexer: NoteIndexing, Sendable {
    private struct State {
        var blocking = false
        var waiting = 0
    }

    private let state = Mutex(State())
    private let release = DispatchSemaphore(value: 0)

    func block() { state.withLock { $0.blocking = true } }

    /// Lets one blocked call (and every later call) through.
    func unblock() {
        let waiting = state.withLock { state -> Int in
            state.blocking = false
            let count = state.waiting
            state.waiting = 0
            return count
        }
        for _ in 0..<waiting { release.signal() }
    }

    var waiting: Int { state.withLock { $0.waiting } }

    func index(title: String, body: String) -> NoteIndexInput {
        let blocks = state.withLock { state -> Bool in
            guard state.blocking else { return false }
            state.waiting += 1
            return true
        }
        if blocks { release.wait() }
        return NoteIndexAdapter().index(title: title, body: body)
    }
}

/// A pasteboard read by `NotePaste` with fixed contents.
final class FakeNotePasteboard: NotePasteboardReading {
    var strings: [NSPasteboard.PasteboardType: String] = [:]
    var datas: [NSPasteboard.PasteboardType: Data] = [:]

    var types: [NSPasteboard.PasteboardType]? { Array(strings.keys) + Array(datas.keys) }
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? { datas[dataType] }
    func string(forType dataType: NSPasteboard.PasteboardType) -> String? { strings[dataType] }
}

/// The HaloNotes fixtures, read from the source tree (design D3).
enum NotesFixtureFiles {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Packages/HaloNotes/Tests/HaloNotesTests/Fixtures")

    static func all() throws -> [(name: String, text: String)] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }.sorted().map {
            name in
            let data = try Data(contentsOf: folder.appending(path: name))
            return (name, String(decoding: data, as: UTF8.self))
        }
    }
}

/// Types `text` at the caret as keystrokes would, as one typing run.
@MainActor func type(_ text: String, in view: HaloTextView) {
    view.breakUndoCoalescing()
    view.insertText(text, replacementRange: view.selectedRange())
}

/// A count kept on the main actor, for closures a test hands to the code under test.
@MainActor final class CallCount {
    var value = 0
}
