import AppKit
import HaloCore
import Synchronization
import Testing

@testable import HaloPlatform

@Suite @MainActor struct TeachHaloTests {
    private static let notes = DictationRig.notes
    private static let spelling = SpellCheckerCommonWords(
        lookup: SpellLookup(
            languages: { ["en"] }, isCorrect: { word, _ in ["send", "it", "to", "the"].contains(word) }))

    /// A pasteboard that counts its reads.
    @MainActor private final class Pasteboard {
        var contents: PasteboardText
        private(set) var reads = 0

        init(_ contents: PasteboardText) { self.contents = contents }

        var reading: PasteboardReading {
            PasteboardReading { [self] in
                reads += 1
                return contents
            }
        }
    }

    private static func ax(selection: String?, focus read: FocusRead = focus(.native)) -> FakeTargetAX {
        let ax = FakeTargetAX(world: World())
        ax.setFocus(read, pid: notes.pid)
        ax.setSelection(selection)
        return ax
    }

    private static func run(
        _ ax: FakeTargetAX, readable: Bool = true, pasteboard: Pasteboard = Pasteboard(.empty),
        last: String? = nil
    ) async -> TeachOutcome {
        await TeachHalo.run(
            app: notes, readable: readable, accessibility: ax, pasteboard: pasteboard.reading, lastText: last,
            spelling: spelling, language: .en)
    }

    @Test func aSelectionAfterAMissGivesAnAlias() async {
        let ax = Self.ax(selection: "Szaphir")
        #expect(await Self.run(ax, last: "send it to Safeer") == .aliased("Szaphir", alias: "Safeer"))
        #expect(ax.selectionReads == 1)
    }

    /// Spelled too differently to match (0.43), and only 0.72 alike by sound: just over `phoneticMinimum`.
    @Test func aMissJustOverThePhoneticMinimumGivesAnAlias() async {
        #expect(
            await Self.run(Self.ax(selection: "Szaphir"), last: "send it to Shafeer")
                == .aliased("Szaphir", alias: "Shafeer"))
    }

    @Test func aSelectionWithoutANearMissIsAdded() async {
        #expect(await Self.run(Self.ax(selection: " Szaphir "), last: "send it to Simon") == .added("Szaphir"))
        #expect(await Self.run(Self.ax(selection: "Szaphir"), last: "send it to Szaphir") == .added("Szaphir"))
        #expect(await Self.run(Self.ax(selection: "Szaphir")) == .added("Szaphir"))
    }

    @Test func anEmptySelectionAsksForOneAndNeverReadsThePasteboard() async {
        let pasteboard = Pasteboard(.text("Szaphir"))
        #expect(await Self.run(Self.ax(selection: ""), pasteboard: pasteboard) == .needsSelection)
        #expect(await Self.run(Self.ax(selection: nil), pasteboard: pasteboard) == .needsSelection)
        #expect(
            await Self.run(Self.ax(selection: "x", focus: focus(.native, secure: true)), pasteboard: pasteboard)
                == .needsSelection)
        #expect(pasteboard.reads == 0)
    }

    @Test func fourWordsAreTooLong() async {
        #expect(await Self.run(Self.ax(selection: "one two three four")) == .tooLong)
        #expect(await Self.run(Self.ax(selection: String(repeating: "a", count: 61))) == .tooLong)
        #expect(await Self.run(Self.ax(selection: "2026")) == .tooLong)
        #expect(await Self.run(Self.ax(selection: "---")) == .tooLong)
    }

    @Test func anUntrustedAppReadsThePasteboardOnceAndAsks() async {
        let ax = Self.ax(selection: "Ignored")
        let pasteboard = Pasteboard(.text("Szaphir\n"))
        #expect(
            await Self.run(ax, readable: false, pasteboard: pasteboard, last: "send it to Safeer")
                == .confirm("Szaphir"))
        #expect(pasteboard.reads == 1)
        #expect(ax.selectionReads == 0)
        #expect(ax.targetReads == 0)
    }

    @Test func aDisabledAccessibilityAPIFallsBackToThePasteboard() async {
        let pasteboard = Pasteboard(.text("Szaphir"))
        #expect(
            await Self.run(Self.ax(selection: nil, focus: .apiDisabled), pasteboard: pasteboard) == .confirm("Szaphir"))
        #expect(pasteboard.reads == 1)
    }

    @Test func aConcealedOrEmptyPasteboardAsksForACopy() async {
        #expect(
            await Self.run(Self.ax(selection: nil), readable: false, pasteboard: Pasteboard(.concealed)) == .needsCopy)
        #expect(await Self.run(Self.ax(selection: nil), readable: false, pasteboard: Pasteboard(.empty)) == .needsCopy)
        #expect(
            await Self.run(Self.ax(selection: nil), readable: false, pasteboard: Pasteboard(.text("  "))) == .needsCopy)
    }

    @Test func aConcealedOrTransientItemIsNeverRead() {
        var reads = 0
        let string: () -> String? = {
            reads += 1
            return "hunter2"
        }
        #expect(
            PasteboardReading.classify(types: [.string, PasteboardWriter.concealedType], string: string) == .concealed)
        #expect(
            PasteboardReading.classify(types: [PasteboardWriter.transientType, .string], string: string) == .concealed)
        #expect(reads == 0)
        #expect(PasteboardReading.classify(types: [.string], string: string) == .text("hunter2"))
        #expect(reads == 1)
        #expect(PasteboardReading.classify(types: [], string: { nil }) == .empty)
    }

    @Test func aServiceSelectionIsAddedWithoutAnyRead() {
        #expect(
            TeachHalo.accept(text: "Szaphir", lastText: nil, spelling: Self.spelling, language: .en)
                == .added("Szaphir"))
        #expect(
            TeachHalo.accept(text: "Szaphir", lastText: "send it to Safeer", spelling: Self.spelling, language: .en)
                == .aliased("Szaphir", alias: "Safeer"))
        #expect(
            TeachHalo.accept(text: "a b c d", lastText: nil, spelling: Self.spelling, language: .en) == .tooLong)
    }

    @Test func aMultiWordTermAliasesASpanOfTheSameLength() {
        let spelling = SpellCheckerCommonWords(
            lookup: SpellLookup(languages: { ["en"] }, isCorrect: { word, _ in ["ask", "about", "it"].contains(word) }))
        #expect(
            TeachHalo.accept(
                text: "Joaquín Núñez", lastText: "ask Joaquin Nunes about it", spelling: spelling, language: .en)
                == .aliased("Joaquín Núñez", alias: "Joaquin Nunes"))
    }

    #if !HALO_APP_STORE
        /// QA round 1 F1: the Teach Halo shortcut reads whatever app is frontmost, Halo included (only the status menu item
        /// checks `canTeach`). macOS answers an AX call on Halo's own pid in process on the calling thread, so every such
        /// call of the live client must run on the main thread, never on the AX queue (add-dictation D20).
        @Test func aTeachReadOfHalosOwnWindowNeverRunsOnTheAXQueue() async {
            let own = ProcessInfo.processInfo.processIdentifier
            let calls = CallLog()
            let client = LiveAccessibilityClient { pid, onMainThread in
                calls.record(pid: pid, onMainThread: onMainThread)
            }
            let halo = FrontmostApp(pid: own, bundleID: "io.github.camkeith.halo", name: "Halo", bundleURL: nil)
            _ = await TeachHalo.run(
                app: halo, readable: true, accessibility: client, pasteboard: Pasteboard(.empty).reading, lastText: nil,
                spelling: Self.spelling, language: .en)
            let seen = calls.entries
            #expect(!seen.isEmpty)
            #expect(seen.allSatisfy { $0.pid == own && $0.onMainThread })
        }
    #endif
}

/// The AX calls a `LiveAccessibilityClient` reported, from whichever thread made them.
private final class CallLog: Sendable {
    private let state = Mutex<[(pid: pid_t, onMainThread: Bool)]>([])

    func record(pid: pid_t, onMainThread: Bool) { state.withLock { $0.append((pid, onMainThread)) } }

    var entries: [(pid: pid_t, onMainThread: Bool)] { state.withLock { $0 } }
}
