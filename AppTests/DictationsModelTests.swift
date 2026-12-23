import AppKit
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo
@testable import HaloUI

/// The live Dictations model (add-dictation-history task 9.1) over a temporary library, a scripted speech service, a
/// player with a recording output and a named pasteboard; never the real store, microphone or clipboard.
@MainActor @Suite(.serialized) struct DictationsModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let clock = DictationsClock(
        now: now, locale: Locale(identifier: "en_GB"), timeZone: TimeZone(identifier: "UTC")!)
    /// Ultra and Apple Speech ready for English, so a dictation by Ultra can be retried with Apple Speech.
    nonisolated static let status = SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en])

    final class LastTranscriptLink {
        var id: UUID?
        var replaced: [(UUID, String)] = []
    }

    /// One engine's state, changed by the test while the model asks for it.
    final class EngineState: Sendable {
        let state: Mutex<SpeechEngineState>

        init(_ state: SpeechEngineState) {
            self.state = Mutex(state)
        }
    }

    final class CaptureFlag {
        var on = true
    }

    final class Counter {
        var count = 0
    }

    /// The speech service's answer held once when armed, so a test can finish a newer read first.
    final class HeldStatus: Sendable {
        let armed = Mutex(false)
        let reached = RetryGate()
        let release = RetryGate()
    }

    /// What the model announced to VoiceOver, in order.
    final class Spoken {
        var lines: [String] = []
    }

    final class RefusingPasteboard: PasteboardStore {
        private(set) var attemptedText: [String] = []
        var changeCount: Int { 1 }
        var accessBehavior: NSPasteboard.AccessBehavior { .default }
        func prepareForNewContents(with options: NSPasteboard.ContentsOptions) -> Int { changeCount }
        func clearContents() -> Int { changeCount }
        func writeObjects(_ objects: [any NSPasteboardWriting]) -> Bool {
            attemptedText.append(contentsOf: objects.compactMap { ($0 as? NSPasteboardItem)?.string(forType: .string) })
            return false
        }
    }

    let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-dictations-tests-\(UUID().uuidString)"))
    let last = LastTranscriptLink()
    let spoken = Spoken()

    func makeModel(
        _ store: any DictationsStore, speech: DictationTranscriber, settings: DictationHistorySettings? = nil,
        history: DictationHistory? = nil, player: TranscriptPlayer? = nil,
        isCapturing: @escaping @MainActor () -> Bool = { false }, personal: Personal? = nil,
        postLibraryOutcome: @escaping @MainActor (NoticeCatalog.LibraryOutcome) -> Void = { _ in },
        cleanup: DictationRetryCleanup? = nil, copyPasteboard: (any PasteboardStore)? = nil,
        copyClock: any Clock<Duration> = ContinuousClock(),
        chord: @escaping @MainActor (Bool) -> String? = { _ in "Fn" },
        status: @escaping @Sendable () async -> SpeechServiceStatus? = { Self.status },
        checks: [SpeechEngineID: SpeechEngineCheck] = [:],
        libraryTryAgain: @escaping @MainActor () -> Void = {},
        dwellClock: any Clock<Duration> = ContinuousClock(), showsDetail: Bool = false,
        movedToTrash: @escaping @MainActor (DictationTrashResult, String) -> Void = { _, _ in },
        writesTitles: @escaping @MainActor () -> Bool = { true }
    ) async -> DictationsModel {
        let last = last
        let spoken = spoken
        let model = DictationsModel(
            retry: DictationRetry(speech: speech, checks: checks, status: status),
            player: player
                ?? TranscriptPlayer(
                    output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: history,
            pasteboard: PasteboardWriter(
                pasteboard: copyPasteboard ?? pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: settings ?? temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                chord: chord,
                lastTranscriptID: { last.id }, writesTitles: writesTitles,
                replaceLastTranscript: { last.replaced.append(($0, $1)) },
                tryAgain: libraryTryAgain, isCapturing: isCapturing, clock: { Self.clock },
                postLibraryOutcome: postLibraryOutcome,
                copyClock: copyClock, dwellClock: dwellClock,
                announce: { spoken.lines.append($0) },
                glossary: { personal?.snapshot.glossary ?? .empty },
                snippets: { personal?.snapshot.snippets ?? .empty },
                commonWords: { words, language in
                    personal?.checker.answers(for: words, language: language) ?? CommonWords()
                },
                learnFromCorrections: { personal?.learn.on ?? true },
                personalization: { personal?.store }, movedToTrash: movedToTrash),
            cleanup: cleanup)
        await model.attach(store)
        if showsDetail { model.detailShown(model.selection) }
        return model
    }

    /// The main window pushes the detail of `id`: it selects its dictation and is on screen.
    func openDetail(_ model: DictationsModel, _ id: String) async {
        model.detailShown(id)
        await model.select(id: id)
    }

    /// The dictionary over the test's library (add-personalization): the store, the main-actor snapshot it publishes
    /// to, a spell checker that finds no word common, and the Learn from my corrections switch.
    @MainActor struct Personal {
        final class Switch {
            var on = true
        }

        let store: PersonalizationStore
        let snapshot: PersonalizationSnapshot
        let checker: SpellCheckerCommonWords
        let learn = Switch()

        init(_ library: TemporaryStore) async {
            let checker = rareWords()
            let snapshot = PersonalizationSnapshot(commonWords: checker, language: { .en })
            store = PersonalizationStore(
                backend: library.store,
                hooks: PersonalizationStore.Hooks(
                    publish: { snapshot.publish($0) }, prepareBoosting: { _ in }, log: { _ in }))
            self.snapshot = snapshot
            self.checker = checker
            await store.rebuild()
        }
    }

    /// QA RES-1, RES-3: with the library closed, Dictations offers the library's Try Again (never a dead end) and
    /// names a full disk.
    @Test func aClosedLibraryOffersTryAgain() async throws {
        final class Calls {
            var tryAgain = 0
            var outOfSpace = false
        }
        let calls = Calls()
        let model = DictationsModel(
            retry: DictationRetry(speech: ScriptedSpeech([]).transcriber, status: { Self.status }),
            player: TranscriptPlayer(
                output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: nil,
            pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                tryAgain: { calls.tryAgain += 1 }, libraryOutOfSpace: { calls.outOfSpace }, clock: { Self.clock }),
            cleanup: nil)
        await model.attach(nil)
        #expect(model.state(voiceOverRunning: false).emptyKind == .libraryLocked)
        #expect(model.state(voiceOverRunning: false).emptyKind.action == .tryAgain)
        model.actions.tryAgain()
        #expect(calls.tryAgain == 1)

        calls.outOfSpace = true
        #expect(model.state(voiceOverRunning: false).emptyKind == .libraryOutOfSpace)
    }

    /// An interrupted-style dictation with one second of audio and no text yet.
    func untranscribed(_ store: LocalStore, at createdAt: Date = Self.now) async throws -> String {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: createdAt, language: "en", mode: "pushToTalk",
            appName: "Notes", bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.markUntranscribed(id: id)
        return DictationHistory.key(id)
    }

    /// A finished dictation with one second of audio, `minutesAgo` before `now`.
    @discardableResult func dictate(
        _ store: LocalStore, _ raw: String, cleaned: String? = nil, minutesAgo: Double,
        replacements: [StoredReplacement] = [], bundleID: String? = nil, cleanupModel: String? = nil
    ) async throws -> UUID {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Self.now.addingTimeInterval(-minutesAgo * 60), language: "en", mode: "pushToTalk",
            appName: "Notes", bundleID: bundleID, expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: raw, cleanedText: cleaned, cleanupModel: cleanupModel,
                engine: SpeechEngineID.ultra.rawValue, language: "en", audioMilliseconds: 1_000,
                decodeMilliseconds: 210, replacements: replacements))
        return id
    }

    @Test func aBlankCleanupCanCopyTheOriginalButABlankCorrectionCannotCopy() async throws {
        let fixture = try await TemporaryStore()
        defer {
            fixture.remove()
            pasteboard.releaseGlobally()
        }
        let session = try await dictate(fixture.store, "original", cleaned: "\t", minutesAgo: 1)
        let id = DictationHistory.key(session)
        try await fixture.store.setAIEditUndone(id: id, true)
        last.id = session
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        await model.toggleAIEdit(id: id)
        #expect(last.replaced.isEmpty)
        #expect(model.state.detail?.shownText == "original")
        #expect(model.state.detail?.undoAIEdit == nil)
        #expect(try await fixture.store.dictation(id: id)?.aiEditUndone == true)
        await model.copy(id: id)
        #expect(pasteboard.string(forType: .string) == "original")

        try await fixture.store.setCorrectedText(id: id, text: "\t")
        let correctedModel = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        #expect(correctedModel.state.detail?.shownText == "")
        #expect(correctedModel.state.detail?.notices.contains(DictationsCopy.correctedByYou) == true)
        await correctedModel.copy(id: id)
        #expect(pasteboard.string(forType: .string) == "original")
        #expect(correctedModel.state.copiedIDs.isEmpty)
        #expect(spoken.lines == ["Copied"])
    }

    /// add-notes-ai D17: the title reaches the row and the detail, Remove takes it away and Undo puts it back.
    @Test func halosTitleShowsAndCanBeRemovedAndUndone() async throws {
        let fixture = try await TemporaryStore()
        defer {
            fixture.remove()
            pasteboard.releaseGlobally()
        }
        let words = "please move the dentist appointment to next week because of the trip"
        let id = DictationHistory.key(try await dictate(fixture.store, words, minutesAgo: 1))
        let title = "Move the dentist appointment"
        #expect(
            try await fixture.store.saveItemTitle(
                title, for: .dictation, id: id, source: words, model: "test/model", at: Self.now))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        #expect(model.state.sections.first?.rows.first?.writtenTitle == title)
        #expect(model.state.detail?.writtenTitle == title)

        undo.beginUndoGrouping()
        await model.removeWrittenTitle(id: id)
        undo.endUndoGrouping()
        #expect(model.state.sections.first?.rows.first?.writtenTitle == nil)
        #expect(model.state.detail?.writtenTitle == nil)
        #expect(try await fixture.store.itemTitleRecord(kind: .dictation, id: id)?.removed == true)

        undo.undo()
        for _ in 0..<500 where model.state.detail?.writtenTitle == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.state.detail?.writtenTitle == title)
        #expect(model.state.sections.first?.rows.first?.writtenTitle == title)
    }

    /// add-notes-ai D19: Undo of a removal brings no title back while Write short titles is off.
    @Test func undoOfARemovalBringsNoTitleBackWithTitlesOff() async throws {
        let fixture = try await TemporaryStore()
        defer {
            fixture.remove()
            pasteboard.releaseGlobally()
        }
        final class Setting {
            var writes = true
            var reads = 0
        }
        let setting = Setting()
        let words = "please move the dentist appointment to next week because of the trip"
        let id = DictationHistory.key(try await dictate(fixture.store, words, minutesAgo: 1))
        #expect(
            try await fixture.store.saveItemTitle(
                "Move the dentist appointment", for: .dictation, id: id, source: words, model: "test/model",
                at: Self.now))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            writesTitles: {
                setting.reads += 1
                return setting.writes
            })
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        undo.beginUndoGrouping()
        await model.removeWrittenTitle(id: id)
        undo.endUndoGrouping()

        setting.writes = false
        #expect(try await fixture.store.deleteWrittenTitles() == 0)
        undo.undo()
        // Undo runs in its own task and asks the setting before it writes.
        for _ in 0..<500 where setting.reads == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(setting.reads == 1)
        #expect(try await fixture.store.writtenTitles(kind: .dictation, ids: [id]).isEmpty)
        #expect(try await fixture.store.itemTitleRecord(kind: .dictation, id: id)?.removed == true)
        #expect(model.state.detail?.writtenTitle == nil)
    }

    @Test func dictationsAreGroupedNewestFirst() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        // Three today (now is 08:00 UTC) and two yesterday.
        var ids: [String] = []
        for (index, minutes) in [10.0, 20, 30, 600, 700].enumerated() {
            let id = try await dictate(
                fixture.store, "sample words \(["alpha", "bravo", "violet", "delta", "echo"][index])",
                minutesAgo: minutes)
            ids.append(DictationHistory.key(id))
        }
        let group = UUID()
        for key in ids.prefix(2) {
            try await fixture.store.setDictationOutcome(
                id: try #require(UUID(uuidString: key)), .inserted, fieldGroupID: group)
        }
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let state = model.state
        #expect(state.sections.map(\.title) == ["Today", "Yesterday"])
        #expect(state.sections.map(\.rows.count) == [3, 2])
        #expect(state.sections[0].rows.map(\.fieldGroupID) == [group, group, nil])
        #expect(state.orderedIDs == ids)
        // Nothing was selected, so the newest is.
        #expect(state.selection == ids[0])
        #expect(state.detail?.shownText == "sample words alpha")
    }

    @Test func copyWritesTheShownTextWithoutMarkers() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "send the report today", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        await model.copy(id: id)
        #expect(pasteboard.string(forType: .string) == "send the report today")
        #expect(model.state.detail?.copyTitle == "Copied")
        #expect(spoken.lines == ["Copied"])
        #expect(await eventually { model.state.detail?.copyTitle == "Copy" })
        let types = pasteboard.pasteboardItems?.first?.types ?? []
        #expect(!types.contains(PasteboardWriter.concealedType))
        #expect(!types.contains(PasteboardWriter.transientType))
        pasteboard.releaseGlobally()
    }

    @Test func refusedCopyDoesNotConfirm() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "keep the source text", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber, copyPasteboard: RefusingPasteboard())
        await model.copy(id: id)
        #expect(model.state.detail?.copyTitle == "Copy")
        #expect(model.state.copiedIDs.isEmpty)
        #expect(spoken.lines.isEmpty)
    }

    @Test func repeatedCopyRestartsConfirmationForTheSameDictation() async throws {
        let fixture = try await TemporaryStore()
        defer {
            fixture.remove()
            pasteboard.releaseGlobally()
        }
        let id = DictationHistory.key(try await dictate(fixture.store, "copy these words twice", minutesAgo: 5))
        let copyClock = TestClock()
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, copyClock: copyClock)

        await model.copy(id: id)
        try #require(await eventually { copyClock.sleepers == 1 })
        copyClock.advance(by: .seconds(1))
        await model.copy(id: id)
        try #require(await eventually { copyClock.sleepers == 1 })
        copyClock.advance(by: .seconds(1))
        #expect(model.state.detail?.copyTitle == "Copied")
        #expect(copyClock.sleepers == 1)
        copyClock.advance(by: .seconds(1))
        #expect(await eventually { model.state.detail?.copyTitle == "Copy" })
        #expect(spoken.lines == ["Copied", "Copied"])
    }

    @Test func copyConfirmsOnAnUnselectedRow() async throws {
        let fixture = try await TemporaryStore()
        defer {
            fixture.remove()
            pasteboard.releaseGlobally()
        }
        let older = DictationHistory.key(try await dictate(fixture.store, "copy the older text", minutesAgo: 10))
        let newer = DictationHistory.key(try await dictate(fixture.store, "keep this detail open", minutesAgo: 5))
        let copyClock = TestClock()
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, copyClock: copyClock)
        try #require(model.state.selection == newer)
        await model.copy(id: newer)
        try #require(await eventually { copyClock.sleepers == 1 })
        copyClock.advance(by: .seconds(1))

        await model.copy(id: older)
        #expect(model.state.copiedID == older)
        #expect(model.state.copiedIDs == [older, newer])
        #expect(model.state.selection == newer)
        #expect(model.state.detail?.copyTitle == "Copied")
        try #require(await eventually { copyClock.sleepers == 2 })
        #expect(pasteboard.string(forType: .string) == "copy the older text")
        copyClock.advance(by: .seconds(1))
        try #require(await eventually { model.state.detail?.copyTitle == "Copy" })
        #expect(model.state.copiedID == older)
        #expect(model.state.copiedIDs == [older])
        copyClock.advance(by: .seconds(1))
        try #require(await eventually { model.state.copiedID == nil })
        #expect(model.state.copiedIDs.isEmpty)
        #expect(model.state.selection == newer)
    }

    /// add-trash-everywhere D2: Delete moves the dictation to Trash with its audio and reports it to the window.
    @Test func deleteMovesTheRowToTrashWithItsAudio() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let keep = DictationHistory.key(try await dictate(fixture.store, "keep this", minutesAgo: 10))
        let gone = DictationHistory.key(try await dictate(fixture.store, "delete this", minutesAgo: 5))
        final class Reports { var results: [DictationTrashResult] = [] }
        let reported = Reports()
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            movedToTrash: { result, _ in reported.results.append(result) })
        #expect(fixture.audioFiles().count == 2)
        await model.delete(id: gone)
        #expect(model.state.orderedIDs == [keep])
        #expect(fixture.audioFiles().count == 2)
        #expect(try await fixture.store.dictation(id: gone) != nil)
        #expect(try await fixture.store.trashRows().map(\.id) == [gone])
        #expect(reported.results.map(\.count) == [1])
        _ = try await fixture.store.undoChangeSet(id: try #require(reported.results.first).changeSetID, at: Date())
        await model.reload()
        #expect(model.state.orderedIDs == [gone, keep])
    }

    /// add-trash-everywhere D8: Delete All Dictations moves every dictation to Trash, and Undo brings them back.
    @Test func trashAllAndItsUndo() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let first = DictationHistory.key(try await dictate(fixture.store, "first", minutesAgo: 10))
        let second = DictationHistory.key(try await dictate(fixture.store, "second", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let outcome = await model.trashAll()
        guard case .moved(let result) = outcome else {
            Issue.record("expected moved, got \(outcome)")
            return
        }
        #expect(result.count == 2)
        #expect(model.state.orderedIDs.isEmpty)
        #expect(fixture.audioFiles().count == 2)
        #expect(await model.trashAll() == .nothing)
        #expect(await model.undoTrash(changeSetID: result.changeSetID))
        #expect(model.state.orderedIDs == [second, first])
    }

    @Test func undoAIEditShowsTheRawTextAndFollowsPasteLast() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let raw = "um send the the report today"
        let session = try await dictate(fixture.store, raw, cleaned: "Send the report today.", minutesAgo: 5)
        let id = DictationHistory.key(session)
        last.id = session
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        #expect(model.state.detail?.undoAIEdit == "Undo AI Edit")
        #expect(model.state.detail?.finenessLine == "50% your words, 50% cleaned up")
        await model.toggleAIEdit(id: id)
        #expect(model.state.detail?.shownText == raw)
        #expect(model.state.detail?.undoAIEdit == "Redo AI Edit")
        #expect(last.replaced.count == 1)
        #expect(last.replaced.first?.0 == session)
        #expect(last.replaced.first?.1 == raw)
        // Not the last transcript: Paste Last is left alone.
        last.id = UUID()
        await model.toggleAIEdit(id: id)
        #expect(model.state.detail?.shownText == "Send the report today.")
        #expect(last.replaced.count == 1)
    }

    @Test func retryKeepsThePreviousTranscriptAcrossARebuild() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let speech = ScriptedSpeech([.success("violet harbor")])
        let model = await makeModel(fixture.store, speech: speech.transcriber)
        let undo = UndoManager()
        model.undoManager = undo
        #expect(model.state.detail?.retry == [DictationEngineOption(id: "appleSpeech", name: "Apple Speech")])
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "violet harbor")
        #expect(model.state.detail?.restorePrevious?.help == "Brings back the Parakeet Ultra transcript.")
        #expect(undo.canUndo)
        #expect(undo.undoActionName == "Retry")

        // The window closed and opened again: the previous transcript is still there.
        let rebuilt = await makeModel(fixture.store, speech: speech.transcriber)
        #expect(rebuilt.state.detail?.shownText == "violet harbor")
        #expect(rebuilt.state.detail?.restorePrevious != nil)
        await rebuilt.restorePrevious(id: id)
        #expect(rebuilt.state.detail?.shownText == "zebra quartz")
    }

    /// Retry then Edit › Undo shows the cleaned text the dictation showed before, not its raw words (QA F2).
    @Test func undoRetryPutsBackTheCleanedText() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(
            try await dictate(
                fixture.store, "um so the meeting is at three", cleaned: "So the meeting is at 3.", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([.success("violet harbor")]).transcriber)
        let undo = UndoManager()
        model.undoManager = undo
        #expect(model.state.detail?.shownText == "So the meeting is at 3.")
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "violet harbor")
        undo.undo()
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while model.state.detail?.shownText != "So the meeting is at 3.", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.state.detail?.shownText == "So the meeting is at 3.")
        #expect(model.state.detail?.undoAIEdit == "Undo AI Edit")
    }

    /// An engine that finishes loading after the list loaded is offered at the next selection (QA F3).
    @Test func retryOffersAnEngineThatFinishedLoadingAfterTheListLoaded() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        try await dictate(fixture.store, "violet harbor", minutesAgo: 1)
        let v2 = EngineState(.loading)
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            status: {
                let state = v2.state.withLock { $0 }
                return SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: state], appleLanguages: [.en])
            })
        let apple = DictationEngineOption(id: "appleSpeech", name: "Apple Speech")
        let parakeet = DictationEngineOption(id: "parakeetV2", name: SpeechEngineID.parakeetV2.displayName)
        #expect(model.state.detail?.retry == [apple])
        v2.state.withLock { $0 = .ready }
        await model.select(id: older)
        #expect(model.state.detail?.retry == [parakeet, apple])
        #expect(model.state.sections.flatMap(\.rows).allSatisfy { $0.menu.contains(.retry([parakeet, apple])) })
    }

    /// While a model loads, a selection's retry engines are read again; an older selection whose read ends last
    /// never replaces the newer selection's detail.
    @Test func aSlowerOlderSelectionKeepsTheNewerDetail() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let newer = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 1))
        let hold = HeldStatus()
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            status: {
                let held = hold.armed.withLock { armed in
                    let was = armed
                    armed = false
                    return was
                }
                if held {
                    await hold.reached.open()
                    await hold.release.wait()
                }
                return SpeechServiceStatus(engines: [.ultra: .ready, .parakeetV2: .loading], appleLanguages: [.en])
            })
        #expect(model.state.detail?.id == newer)
        hold.armed.withLock { $0 = true }
        let first = Task { await model.select(id: older) }
        await hold.reached.wait()
        await model.select(id: newer)
        #expect(model.state.detail?.id == newer)
        await hold.release.open()
        await first.value
        #expect(model.state.selection == newer)
        #expect(model.state.detail?.id == newer)
        #expect(model.state.detail?.shownText == "violet harbor")
    }

    /// A first load that cannot read the list shows why with Try Again, not a skeleton that stays (QA F12).
    @Test func aFailedFirstLoadOffersTryAgain() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        try await dictate(fixture.store, "zebra quartz", minutesAgo: 5)
        let failing = FailingList(fixture.store)
        let reopened = Counter()
        let model = await makeModel(
            failing, speech: ScriptedSpeech([]).transcriber, libraryTryAgain: { reopened.count += 1 })
        let state = model.state(voiceOverRunning: false)
        #expect(state.emptyKind == .unavailable)
        #expect(state.emptyKind.actionTitle == "Try Again")
        #expect(model.libraryInputs.rowDates == nil)

        // The library is open, so Try Again reads the list again here instead of asking the app to reopen it.
        failing.failing.withLock { $0 = false }
        model.actions.tryAgain()
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while model.state.detail?.shownText != "zebra quartz", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.state(voiceOverRunning: false).emptyKind == .none)
        #expect(model.state.detail?.shownText == "zebra quartz")
        #expect(model.libraryInputs.rowDates?.count == 1)
        #expect(reopened.count == 0)
    }

    /// Transcribe and the failure notice's Retry go around a failed check as dictation does (add-model-self-test D9).
    @Test(arguments: [true, false]) func theFirstPassGoesAroundAFailedCheck(inPlace: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await untranscribed(fixture.store)
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success("the right words")]).transcriber,
            checks: [.ultra: .failed(.transcriptMismatch), .appleSpeech: .passed])
        if inPlace {
            #expect(await model.retryInPlace(id: id) != nil)
        } else {
            await model.transcribe(id: id)
        }
        let stored = try #require(try await fixture.store.dictation(id: id))
        #expect(stored.rawText == "the right words")
        #expect(stored.engine == SpeechEngineID.appleSpeech.rawValue)
    }

    #if DEBUG
        @Test func inPlaceRetryPublishesPendingAudioBeforeTranscribing() async throws {
            let fixture = try await TemporaryStore()
            defer { fixture.remove() }
            try await fixture.store.enableIndependentJournalForTesting()
            let id = try await untranscribed(fixture.store)
            #expect(try await fixture.store.dictation(id: id) == nil)
            let pending = try #require(try await fixture.store.historyDictation(id: id, verifyingRetryAudio: true))
            let model = await makeModel(
                fixture.store, speech: ScriptedSpeech([.success("the recovered words")]).transcriber)

            let retried = try #require(await model.retryInPlace(id: id))
            #expect(retried.id == pending.id)
            #expect(retried.recordingID == pending.recordingID)
            #expect(retried.state == .done)
            #expect(retried.rawText == "the recovered words")
            #expect(try await fixture.store.search(.dictation, query: "recovered") == [id])
            await fixture.store.close()
        }
    #endif

    @Test(arguments: [true, false]) func inPlaceRetryReturnsOnlyItsOwnCommit(firstPassWins: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await untranscribed(fixture.store)
        let finishing = RetryGate()
        let release = RetryGate()
        let raw = "um send the report comma then book the room"
        let speech = DictationTranscriber(
            prewarm: { _, _ in }, begin: { _ in .appleSpeech }, append: { _, _ in },
            finish: { _ in
                await finishing.open()
                await release.wait()
                return historyTranscript(raw, engine: .appleSpeech)
            }, cancel: { _ in })
        let model = await makeModel(fixture.store, speech: speech, cleanup: rulesRetryCleanup())
        let pending = Task { await model.retryInPlace(id: id) }
        await finishing.wait()
        do {
            if firstPassWins {
                let fields = DictationTextFields(
                    rawText: "Other pass", engine: SpeechEngineID.ultra.rawValue, language: "en",
                    audioMilliseconds: 1_000, decodeMilliseconds: 70)
                let wrote = try await fixture.store.setDictationText(id: id, fields: fields, audioExpiresAt: nil)
                #expect(wrote)
            }
        } catch {
            await release.open()
            _ = await pending.value
            throw error
        }
        await release.open()
        let result = await pending.value
        let stored = try #require(try await fixture.store.dictation(id: id))
        #expect(stored.state == .done)
        #expect(stored.previousText == nil)
        #expect(stored.hasAudio)
        #expect(spoken.lines.isEmpty)
        if firstPassWins {
            #expect(result == nil)
            #expect(stored.rawText == "Other pass")
            #expect(stored.engine == SpeechEngineID.ultra.rawValue)
            #expect(stored.decodeMilliseconds == 70)
            #expect(model.state.detail?.shownText == "Other pass")
        } else {
            let committed = try #require(result)
            #expect(committed == stored)
            #expect(stored.rawText == raw)
            #expect(stored.shownText != raw)
            #expect(stored.engine == SpeechEngineID.appleSpeech.rawValue)
            #expect(stored.decodeMilliseconds == 210)
            #expect(stored.cleanupModel == "rules")
            let session = try #require(UUID(uuidString: id))
            let adoption = NoticeCenter.RetryResult(committed: committed, session: session)
            #expect(adoption.words.sessionID == session)
            #expect(adoption.words.text == stored.shownText)
            #expect(adoption.words.rawText == raw)
            #expect(adoption.hallmark?.text == "on this Mac · Apple Speech · 0.21 s")
            #expect(adoption.hallmark?.help == "on this Mac · Apple Speech · 0.21 s · cleaned up by rules")
        }
    }

    /// A retry cleans the new words as dictation does (add-dictation-cleanup D11), so a dictation with fillers and
    /// spoken punctuation shows Undo AI Edit and a fineness line below 100%.
    @Test func aRetryCleansTheNewWords() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let raw = "um send the report comma then book the room"
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success(raw)]).transcriber, cleanup: rulesRetryCleanup())
        await model.retry(id: id, engine: "appleSpeech")
        let stored = try #require(try await fixture.store.dictation(id: id))
        #expect(stored.rawText == raw)
        #expect(stored.cleanedText != raw)
        #expect(!stored.cleanedText.contains("um "))
        #expect(stored.cleanupModel == "rules")
        #expect(stored.cleanupMilliseconds != nil)
        #expect(model.state.detail?.shownText == stored.cleanedText)
        #expect(model.state.detail?.undoAIEdit == "Undo AI Edit")
        #expect(model.state.detail?.finenessLine?.hasSuffix("cleaned up") == true)
        await model.toggleAIEdit(id: id)
        #expect(model.state.detail?.shownText == raw)
    }

    /// A retry stores the retry transcript's speech time and spoken word count, replacing the old ones
    /// (add-speech-timing D7). The scripted service reports a speech time for any engine; only the hand-off is tested.
    @Test func aRetryStoresItsSpeechTimeAndWordCount() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let speech = ScriptedSpeech([.success("send the report to the team today")], speechMilliseconds: 2_480)
        let model = await makeModel(fixture.store, speech: speech.transcriber)
        await model.retry(id: id, engine: "appleSpeech")
        let stored = try #require(try await fixture.store.dictation(id: id))
        #expect(stored.rawText == "send the report to the team today")
        #expect(stored.wordCount == 7)
        #expect(stored.speechMilliseconds == 2_480)
    }

    /// A retry that hears only fillers cleans to nothing; history keeps the raw words as the text, with no Undo AI
    /// Edit (add-dictation-cleanup D11; develop integration review findings 1 and 2).
    @Test func aFillerOnlyRetryKeepsTheRawWords() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success("um uh")]).transcriber, cleanup: rulesRetryCleanup())
        await model.retry(id: id, engine: "appleSpeech")
        let stored = try #require(try await fixture.store.dictation(id: id))
        #expect(stored.rawText == "um uh")
        #expect(stored.cleanedText == "um uh")
        #expect(stored.cleanupModel == "rules")
        #expect(model.state.detail?.shownText == "um uh")
        #expect(model.state.detail?.undoAIEdit == nil)
    }

    @Test func aFailedRetryLeavesTheTextAndSaysSo() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.failure(.engineFailed(description: "test"))]).transcriber)
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "zebra quartz")
        #expect(model.state.detail?.failureLine == "Couldn't transcribe with Apple Speech. The text is unchanged.")
        #expect(spoken.lines.last == "Couldn't transcribe with Apple Speech. The text is unchanged.")
        #expect(try await fixture.store.dictation(id: id)?.previousText == nil)
    }

    @Test func aRunningRetryShowsProgressWithoutRetryOrDelete() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let gate = RetryGate()
        let speech = DictationTranscriber(
            prewarm: { _, _ in }, begin: { $0.preferredEngine ?? .ultra }, append: { _, _ in },
            finish: { _ in
                await gate.wait()
                return historyTranscript("violet harbor", engine: .appleSpeech)
            },
            cancel: { _ in })
        let model = await makeModel(fixture.store, speech: speech)
        let run = Task { await model.retry(id: id, engine: "appleSpeech") }
        #expect(await eventually { model.state.detail?.progress != nil && !spoken.lines.isEmpty })
        #expect(model.state.detail?.progress == "Transcribing")
        // Retry and Delete stay in place, dimmed, so focus does not leave the footer.
        #expect(model.state.detail?.retry == [DictationEngineOption(id: "appleSpeech", name: "Apple Speech")])
        #expect(model.state.detail?.actionsEnabled == false)
        #expect(model.state.sections.first?.rows.first?.menu.contains(.delete) == false)
        #expect(spoken.lines == ["Transcribing"])
        await gate.open()
        await run.value
        #expect(model.state.detail?.progress == nil)
        #expect(model.state.detail?.actionsEnabled == true)
        #expect(model.state.detail?.shownText == "violet harbor")
        #expect(spoken.lines == ["Transcribing", "Transcribed"])
    }

    /// D9: Undo puts the retry's inverse on the redo stack, so Redo works and a second Undo is not a toggle.
    @Test func undoAndRedoARetry() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([.success("violet harbor")]).transcriber)
        let undo = UndoManager()
        model.undoManager = undo
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "violet harbor")

        undo.undo()
        #expect(undo.canRedo)
        #expect(undo.redoActionName == "Retry")
        #expect(!undo.canUndo)
        #expect(await eventually { model.state.detail?.shownText == "zebra quartz" })
        #expect(try await fixture.store.dictation(id: id)?.rawText == "zebra quartz")

        undo.redo()
        #expect(undo.canUndo)
        #expect(!undo.canRedo)
        #expect(await eventually { model.state.detail?.shownText == "violet harbor" })
        #expect(try await fixture.store.dictation(id: id)?.rawText == "violet harbor")
    }

    /// D4: launch recovery's pass shows the Writing motion and offers no Transcribe, Retry or Delete meanwhile.
    @Test func aRecoveryPassShowsProgress() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = try await untranscribed(fixture.store)
        let history = DictationHistory(settings: temporaryHistorySettings(), pausePlayback: {})
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, history: history)
        model.start()
        #expect(model.state.detail?.transcribe == "Transcribe")
        var shown = false
        let deadline = ContinuousClock.now + waitLimit(.seconds(2))
        while !shown, ContinuousClock.now < deadline {
            await history.post(.transcribing(id: id))
            try await Task.sleep(for: .milliseconds(10))
            shown = model.state.detail?.progress != nil
        }
        #expect(model.state.detail?.progress == "Transcribing")
        #expect(model.state.detail?.transcribe == "Transcribe")
        #expect(model.state.detail?.actionsEnabled == false)
        #expect(model.state.sections.first?.rows.first?.transcribing == true)
        // The user's Transcribe is refused while recovery works on the item.
        await model.transcribe(id: id)
        #expect(try await fixture.store.dictation(id: id)?.state == .untranscribed)
        await history.post(.changed(id: id))
        #expect(await eventually { model.state.detail?.progress == nil })
        #expect(model.state.detail?.transcribe == "Transcribe")
    }

    /// "Until transcribed": a dictation transcribed from Dictations loses its audio as soon as its text lands.
    @Test func transcribeUnderUntilTranscribedShredsTheAudio() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let settings = temporaryHistorySettings()
        settings.audio = .untilTranscribed
        // The window is measured against the wall clock, so this dictation began a minute ago, not at the fixed `now`.
        let id = try await untranscribed(fixture.store, at: Date().addingTimeInterval(-60))
        #expect(fixture.audioFiles().count == 1)
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success("violet harbor")]).transcriber, settings: settings)
        await model.transcribe(id: id)
        let record = try #require(try await fixture.store.dictation(id: id))
        #expect(record.rawText == "violet harbor")
        #expect(!record.hasAudio)
        #expect(fixture.audioFiles().isEmpty)
    }

    /// D8, D9: the detail reads its recording when it opens; playback never starts into a live recording, and a
    /// selection change while the audio is read drops that read and unloads.
    @Test func playIsDroppedWhenCapturingOrTheSelectionMoved() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        let newer = DictationHistory.key(try await dictate(fixture.store, "newer words", minutesAgo: 5))
        let output = TranscriptPlayerTests.FakeOutput()
        let player = TranscriptPlayer(output: output, clock: TestClock(), defaults: temporaryDefaults())
        let capturing = CaptureFlag()
        let gated = GatedReads(fixture.store)
        let model = await makeModel(
            gated, speech: ScriptedSpeech([]).transcriber, player: player, isCapturing: { capturing.on },
            showsDetail: true)
        #expect(model.state.selection == newer)
        #expect(await eventually { player.loadedID == newer })
        #expect(model.state.detail?.player?.availability == .ready)
        await model.play(id: newer)
        #expect(!output.calls.contains("play"))

        capturing.on = false
        await gated.close()
        await openDetail(model, older)
        #expect(player.loadedID == nil)
        let play = Task { await model.play(id: older) }
        #expect(await eventually { gated.waiting })
        await openDetail(model, newer)
        await gated.open()
        await play.value
        #expect(player.loadedID != older)
        #expect(!output.calls.contains("play"))

        await model.play(id: newer)
        #expect(player.loadedID == newer)
        #expect(output.calls.contains("play"))
        model.stopPlayback()
        #expect(player.loadedID == nil)
    }

    @Test func aRefusedDictationDeleteKeepsTheSelectionAndPostsOneToast() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "send the report today", minutesAgo: 5))
        let rig = NotchRig()
        let toast = NoticeCenterTests.FakeToast()
        rig.notices.toast = toast
        let model = await makeModel(
            FailingStore(fixture.store), speech: ScriptedSpeech([]).transcriber,
            postLibraryOutcome: { rig.notices.post(NoticeCatalog.library($0)) })
        await model.select(id: id)

        #expect(await model.delete(id: id) == .failed)
        #expect(model.state.selection == id)
        #expect(model.state.detail?.failureLine == nil)
        #expect(spoken.lines.isEmpty)
        #expect(toast.shown?.notice.title == "Couldn't delete this dictation")
        #expect(toast.shown?.notice.detail == "The dictation was kept.")
        #expect(rig.announcements.texts == ["Couldn't delete this dictation The dictation was kept."])
        #expect(try await fixture.store.dictation(id: id) != nil)
        #expect(await model.deleteAll() == .failed)
    }

    @Test(arguments: [false, true], [false, true])
    func emptyStateNamesTheInstructedKeyWithAnActingGlobe(fallback: Bool, voiceOverRunning: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let name = "DictationsModelTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = DictationSettings(defaults: defaults, globe: { .emojiAndSymbols })
        settings.key = .fn
        settings.controlOption = fallback

        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            chord: { voiceOverRunning in
                DictationsModel.chordName(
                    key: settings.key, globeFree: false, controlOption: settings.controlOption,
                    voiceOverRunning: voiceOverRunning)
            })
        let expected = fallback && !voiceOverRunning ? "Control and Option" : "Fn"
        let sentence = try #require(model.state(voiceOverRunning: voiceOverRunning).emptyKind.sentence)
        #expect(sentence.hasPrefix("Hold \(expected) in any app and speak."))
    }

    // MARK: Replacements, corrections and learning (add-personalization tasks 9.1 to 9.3)

    static let safeer = StoredReplacement(
        original: "Safeer", replacement: "Szaphir", occurrence: 0, kind: .alias, source: .dictionary)

    @Test func undoOfTheLastDictationsReplacementFollowsPasteLastAndStopsThePair() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        _ = try await personal.store.edit { try await $0.addWord(term: "Szaphir", aliases: ["Safeer"]) }
        #expect(
            SnapPass.apply(
                "send it to Safeer", glossary: personal.snapshot.glossary.glossary,
                commonWords: personal.snapshot.glossary.termWords
            ).text == "send it to Szaphir")
        let session = try await dictate(
            fixture.store, "send it to Szaphir", minutesAgo: 5, replacements: [Self.safeer])
        last.id = session
        let id = DictationHistory.key(session)
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        #expect(model.state.detail?.markers.map(\.row) == ["Safeer \u{2192} Szaphir, from your dictionary"])

        await model.undoReplacement(id: id, ordinal: 0)
        #expect(model.state.detail?.shownText == "send it to Safeer")
        #expect(model.state.detail?.markers.isEmpty == true)
        #expect(last.replaced.map(\.1) == ["send it to Safeer"])
        #expect(try await fixture.store.dictation(id: id)?.replacements.first?.undone == true)
        // The rebuilt glossary carries the tombstone: the next dictation keeps "Safeer".
        let next = SnapPass.apply(
            "send it to Safeer", glossary: personal.snapshot.glossary.glossary,
            commonWords: personal.snapshot.glossary.termWords)
        #expect(next.text == "send it to Safeer")
        #expect(next.replacements.isEmpty)
    }

    @Test func undoAllRestoresEveryReplacement() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        var second = Self.safeer
        second.occurrence = 1
        let id = DictationHistory.key(
            try await dictate(
                fixture.store, "Szaphir met Szaphir", minutesAgo: 5, replacements: [Self.safeer, second]))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        #expect(model.state.detail?.undoAll == true)
        await model.undoAllReplacements(id: id)
        #expect(model.state.detail?.shownText == "Safeer met Safeer")
        #expect(model.state.detail?.markers.isEmpty == true)
        // Not the last dictation: Paste Last Transcript is not touched.
        #expect(last.replaced.isEmpty)
    }

    /// Undo All, Correct… and Add to Dictionary are each one Edit › Undo, with Redo (D10, D11).
    @Test func undoAllIsUndoableFromTheEditMenu() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        var second = Self.safeer
        second.occurrence = 1
        let session = try await dictate(
            fixture.store, "Szaphir met Szaphir", minutesAgo: 5, replacements: [Self.safeer, second])
        last.id = session
        let id = DictationHistory.key(session)
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        let undo = UndoManager()
        model.undoManager = undo
        await model.undoAllReplacements(id: id)
        #expect(model.state.detail?.shownText == "Safeer met Safeer")
        #expect(undo.undoActionName == "Restore All Spoken Words")
        #expect(personal.snapshot.glossary.glossary.tombstones.count == 1)

        undo.undo()
        #expect(await eventually { model.state.detail?.shownText == "Szaphir met Szaphir" })
        #expect(model.state.detail?.markers.count == 2)
        #expect(last.replaced.last?.1 == "Szaphir met Szaphir")
        #expect(await eventually { personal.snapshot.glossary.glossary.tombstones.isEmpty })
        #expect(try await fixture.store.tombstones().isEmpty)

        #expect(undo.canRedo)
        undo.redo()
        #expect(await eventually { model.state.detail?.shownText == "Safeer met Safeer" })
        #expect(try await fixture.store.tombstones().count == 1)
    }

    @Test func aCorrectionIsUndoableFromTheEditMenu() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let session = try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5)
        last.id = session
        let id = DictationHistory.key(session)
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        let undo = UndoManager()
        model.undoManager = undo
        await model.correct(id: id, text: "send it to Szaphir")
        #expect(undo.undoActionName == "Correction")
        #expect(try await fixture.store.dictionaryEntries().map(\.term) == ["Szaphir"])

        undo.undo()
        #expect(await eventually { model.state.detail?.shownText == "send it to Safeer" })
        #expect(try await fixture.store.dictation(id: id)?.correctedText == nil)
        #expect(last.replaced.last?.1 == "send it to Safeer")
        #expect(await eventuallyAsync { (try? await fixture.store.dictionaryEntries().isEmpty) == true })
        #expect(model.state.detail?.learnedLine == nil)
        #expect(model.state.detail?.notices.contains(DictationsCopy.correctedByYou) == false)

        undo.redo()
        #expect(await eventually { model.state.detail?.shownText == "send it to Szaphir" })
        #expect(try await fixture.store.dictation(id: id)?.correctedText == "send it to Szaphir")
    }

    @Test func anAddFromThePopoverIsUndoableFromTheEditMenu() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        _ = try await dictate(
            fixture.store, "thanks Oluwaseun", minutesAgo: 5,
            replacements: [
                StoredReplacement(
                    original: "Oluwasean", replacement: "Oluwaseun", occurrence: 0, kind: .fuzzy, source: .screen)
            ])
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        let undo = UndoManager()
        model.undoManager = undo
        await model.addToDictionary(term: "Oluwaseun")
        #expect(undo.undoActionName == "Add Word")
        undo.undo()
        #expect(await eventually { model.state.detail?.markers.first?.addToDictionary == true })
        #expect(try await fixture.store.dictionaryEntries().isEmpty)
        undo.redo()
        #expect(await eventually { model.state.detail?.markers.first?.addToDictionary == false })
        #expect(try await fixture.store.dictionaryEntries().map(\.term) == ["Oluwaseun"])
    }

    /// Edit › Correct Dictation… and the row menu's Correct… (⌘E) push the detail and open its sheet once (D11).
    @Test func correctFromAMenuOpensTheDetailsSheetOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let library = LibraryWindowModel(store: nil, defaults: LibraryTestStore.defaults())
        library.state.ownedSections = LibraryOwnerViews.sections
        library.state.select(.section(.dictations))
        #expect(model.canCorrect(id: id))
        #expect(!model.canCorrect(id: "missing"))
        #expect(LibraryOwnerViews.correctableDictation(library: library, dictations: model) == id)

        LibraryOwnerViews.requestCorrect(id, library: library, dictations: model)
        #expect(library.state.path == [.item(.dictation, id)])
        #expect(await eventually { model.state.detail?.opensCorrect == true })
        #expect(LibraryOwnerViews.correctableDictation(library: library, dictations: model) == id)
        // Asking again while the detail shows does not push it twice.
        LibraryOwnerViews.requestCorrect(id, library: library, dictations: model)
        #expect(library.state.path == [.item(.dictation, id)])
        model.actions.correctOpened()
        #expect(model.state.detail?.opensCorrect == false)
    }

    @Test func aNameOnScreenIsAddedFromItsPopover() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        _ = try await dictate(
            fixture.store, "thanks Oluwaseun", minutesAgo: 5,
            replacements: [
                StoredReplacement(
                    original: "Oluwasean", replacement: "Oluwaseun", occurrence: 0, kind: .fuzzy, source: .screen)
            ])
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        #expect(model.state.detail?.markers.first?.addToDictionary == true)
        await model.addToDictionary(term: "Oluwaseun")
        let entries = try await fixture.store.dictionaryEntries()
        #expect(entries.map(\.term) == ["Oluwaseun"])
        #expect(entries.first?.source == .manual)
        #expect(model.state.detail?.markers.first?.addToDictionary == false)
    }

    @Test func aCorrectionStoresTheTextAndLearnsThePair() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let session = try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5)
        last.id = session
        let id = DictationHistory.key(session)
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        #expect(model.state.detail?.correct == true)

        await model.correct(id: id, text: "send it to Szaphir")
        #expect(try await fixture.store.dictation(id: id)?.correctedText == "send it to Szaphir")
        #expect(model.state.detail?.shownText == "send it to Szaphir")
        #expect(last.replaced.map(\.1) == ["send it to Szaphir"])
        let entries = try await fixture.store.dictionaryEntries()
        #expect(entries.map(\.term) == ["Szaphir"])
        #expect(entries.first?.source == .learned)
        let aliases = try await fixture.store.aliases(entryID: nil)
        #expect(aliases.map(\.text) == ["Safeer"])
        #expect(aliases.first?.learnedVia == .correction)
        #expect(
            model.state.detail?.learnedLine == "Halo will write \u{201C}Szaphir\u{201D} for \u{201C}Safeer\u{201D}.")

        // Undo removes the pair and the line; the corrected text stays.
        await model.undoLearned()
        #expect(try await fixture.store.dictionaryEntries().isEmpty)
        #expect(try await fixture.store.aliases(entryID: nil).isEmpty)
        #expect(model.state.detail?.learnedLine == nil)
        #expect(model.state.detail?.shownText == "send it to Szaphir")
    }

    /// Correct… also says whether the owner keeps the final period in that kind of writing
    /// (add-writing-styles-and-languages D8), and its Undo takes that back.
    @Test func aCorrectionTeachesItsPunctuationAndUndoTakesItBack() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let slack = "com.tinyspeck.slackmacgap"
        let id = DictationHistory.key(
            try await dictate(
                fixture.store, "send it to Jon", cleaned: "Send it to Jon", minutesAgo: 5, bundleID: slack,
                cleanupModel: "rules"))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal, cleanup: rulesRetryCleanup())
        let undo = UndoManager()
        model.undoManager = undo
        await model.correct(id: id, text: "Send it to Jon.")
        let signs = try await fixture.store.writingSigns()
        #expect(signs.map(\.kind) == [.workChat])
        #expect(signs.map(\.trait) == [.finalPeriod] && signs.map(\.value) == [.keep])
        undo.undo()
        #expect(await eventuallyAsync { (try? await fixture.store.writingSigns().isEmpty) == true })
    }

    /// Nothing is read from a rewording, from an app without a kind, from raw words, or with learning off.
    @Test func aCorrectionThatSaysNothingAboutStyleStoresNothing() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let slack = "com.tinyspeck.slackmacgap"
        func corrected(
            _ text: String, bundleID: String?, cleanupModel: String? = "rules", learns: Bool = true
        ) async throws -> Int {
            let id = DictationHistory.key(
                try await dictate(
                    fixture.store, "send it to Jon", cleaned: "Send it to Jon", minutesAgo: 5, bundleID: bundleID,
                    cleanupModel: cleanupModel))
            personal.learn.on = learns
            let model = await makeModel(
                fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal,
                cleanup: rulesRetryCleanup())
            await model.correct(id: id, text: text)
            return try await fixture.store.writingSigns().count
        }
        #expect(try await corrected("Please ask Cameron for the deck.", bundleID: slack) == 0)
        #expect(try await corrected("Send it to Jon.", bundleID: "com.apple.Notes") == 0)
        #expect(try await corrected("Send it to Jon.", bundleID: slack, cleanupModel: nil) == 0)
        #expect(try await corrected("Send it to Jon.", bundleID: slack, learns: false) == 0)
        #expect(try await corrected("Send it to Jon.", bundleID: slack) == 1)
    }

    @Test func theLearnedLineGoesWithTheSelection() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let other = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 10))
        let id = DictationHistory.key(try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        await model.correct(id: id, text: "send it to Szaphir")
        #expect(model.state.detail?.learnedLine != nil)
        await model.select(id: other)
        await model.select(id: id)
        #expect(model.state.detail?.learnedLine == nil)
    }

    @Test func learningOffStoresTheTextOnly() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        personal.learn.on = false
        let id = DictationHistory.key(try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        await model.correct(id: id, text: "send it to Szaphir")
        #expect(try await fixture.store.dictation(id: id)?.correctedText == "send it to Szaphir")
        #expect(try await fixture.store.dictionaryEntries().isEmpty)
        #expect(model.state.detail?.learnedLine == nil)
    }

    @Test func aRewriteStoresTheTextAndLearnsNothing() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        let id = DictationHistory.key(try await dictate(fixture.store, "send it to Safeer", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, personal: personal)
        await model.correct(id: id, text: "Please call Maureen Whitfield tomorrow")
        #expect(try await fixture.store.dictation(id: id)?.correctedText == "Please call Maureen Whitfield tomorrow")
        #expect(try await fixture.store.dictionaryEntries().isEmpty)
        #expect(model.state.detail?.learnedLine == nil)
    }

    @Test func aRetryAppliesTheDictionary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        _ = try await personal.store.edit { try await $0.addWord(term: "Szaphir", aliases: ["Safeer"]) }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success("send it to Safeer")]).transcriber, personal: personal)
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "send it to Szaphir")
        let record = try #require(try await fixture.store.dictation(id: id))
        #expect(record.rawText == "send it to Szaphir")
        #expect(record.replacements.map(\.original) == ["Safeer"])
        #expect(record.replacements.map(\.kind) == [.alias])
        #expect(model.state.detail?.markers.count == 1)
    }

    @Test func aRetryOfACorrectedDictationAsksFirst() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        try await fixture.store.setCorrectedText(id: id, text: "zebra quartz corrected")
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([.success("violet harbor")]).transcriber)

        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.retryConfirmation == "Retry replaces your corrected text.")
        #expect(model.state.detail?.shownText == "zebra quartz corrected")
        // Cancel changes nothing.
        await model.confirmRetry(false)
        #expect(model.state.detail?.retryConfirmation == nil)
        #expect(try await fixture.store.dictation(id: id)?.correctedText == "zebra quartz corrected")
        #expect(try await fixture.store.dictation(id: id)?.previousText == nil)

        await model.retry(id: id, engine: "appleSpeech")
        await model.confirmRetry(true)
        #expect(model.state.detail?.retryConfirmation == nil)
        #expect(model.state.detail?.shownText == "violet harbor")
        #expect(try await fixture.store.dictation(id: id)?.correctedText == nil)
    }

    @Test func aRestoreClearsTheCorrectionAndTheReplacements() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let personal = await Personal(fixture)
        _ = try await personal.store.edit { try await $0.addWord(term: "Szaphir", aliases: ["Safeer"]) }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.success("send it to Safeer")]).transcriber, personal: personal)
        await model.retry(id: id, engine: "appleSpeech")
        await model.correct(id: id, text: "send it to Szaphir today")
        #expect(try await fixture.store.dictation(id: id)?.replacements.count == 1)
        await model.restorePrevious(id: id)
        let record = try #require(try await fixture.store.dictation(id: id))
        #expect(record.correctedText == nil)
        #expect(record.replacements.isEmpty)
        #expect(model.state.detail?.shownText == "zebra quartz")
        #expect(model.state.detail?.markers.isEmpty == true)
    }

    @Test func undoAIEditIsDisabledWhileCorrectedTextExists() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(
            try await dictate(fixture.store, "send it to safeer", cleaned: "Send it to Safeer.", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        #expect(model.state.detail?.undoAIEdit == "Undo AI Edit")
        #expect(model.state.sections.first?.rows.first?.menu.contains(.toggleAIEdit(undone: false)) == true)

        await model.correct(id: id, text: "Send it to Szaphir.")
        #expect(model.state.detail?.undoAIEdit == nil)
        #expect(model.state.detail?.notices.contains(DictationsCopy.correctedByYou) == true)
        #expect(model.state.sections.first?.rows.first?.menu.contains(.toggleAIEdit(undone: false)) == false)
        await model.toggleAIEdit(id: id)
        #expect(try await fixture.store.dictation(id: id)?.aiEditUndone == false)
        #expect(model.state.detail?.shownText == "Send it to Szaphir.")
    }

    @Test func theUndoAIEditViewKeepsTheDictionarySpelling() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        // As history stores it: the raw text is the snapped text, so it has the dictionary's spelling (D23).
        let id = DictationHistory.key(
            try await dictate(
                fixture.store, "ask Joaqu\u{ED}n about it", cleaned: "Ask Joaqu\u{ED}n about it.", minutesAgo: 5,
                replacements: [
                    StoredReplacement(
                        original: "joaquin", replacement: "Joaqu\u{ED}n", occurrence: 0, kind: .exact,
                        source: .dictionary)
                ]))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        #expect(model.state.detail?.markers.count == 1)
        await model.toggleAIEdit(id: id)
        #expect(model.state.detail?.shownText == "ask Joaqu\u{ED}n about it")
        #expect(model.state.detail?.markers.isEmpty == true)
    }

    @Test(arguments: [false, true], [false, true])
    func emptyStateNamesAnAvailableDictationKey(controlOption: Bool, voiceOverRunning: Bool) {
        func hint(_ key: DictationKey, globeFree: Bool) -> String? {
            DictationsModel.chordName(
                key: key, globeFree: globeFree, controlOption: controlOption, voiceOverRunning: voiceOverRunning)
        }

        #expect(hint(.fn, globeFree: true) == "Fn")
        let occupiedGlobeHint = controlOption && !voiceOverRunning ? "Control and Option" : "Fn"
        #expect(hint(.fn, globeFree: false) == occupiedGlobeHint)
        for globeFree in [false, true] {
            #expect(hint(.rightOption, globeFree: globeFree) == "Right Option")
            #expect(hint(.rightCommand, globeFree: globeFree) == "Right Command")
            #expect(hint(.controlOption, globeFree: globeFree) == (voiceOverRunning ? nil : "Control and Option"))
        }
    }

    @Test func emptyHintOffersDictationSettingsWhenVoiceOverUsesTheSelectedChord() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            chord: { voiceOverRunning in
                DictationsModel.chordName(
                    key: .controlOption, globeFree: true, controlOption: true, voiceOverRunning: voiceOverRunning)
            })

        let ready = model.state(voiceOverRunning: false).emptyKind
        #expect(ready.sentence?.hasPrefix("Hold Control and Option in any app and speak.") == true)
        #expect(ready.action == .openPrivacySettings)
        let conflict = model.state(voiceOverRunning: true).emptyKind
        #expect(
            conflict.sentence
                == "VoiceOver uses Control and Option. Choose another dictation key in Settings. Each dictation is kept here, encrypted, for 30 days."
        )
        #expect(conflict.action == .openDictationSettings)
        #expect(model.state(voiceOverRunning: false).emptyKind == ready)
    }

    @Test func emptyHintUpdatesForVoiceOverWithoutReloadingTheLibrary() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([]).transcriber,
            chord: { voiceOverRunning in
                DictationsModel.chordName(
                    key: .fn, globeFree: false, controlOption: true, voiceOverRunning: voiceOverRunning)
            })

        let fallback = DictationsEmptyKind.empty(chord: "Control and Option", windowWords: "30 days")
        #expect(model.state(voiceOverRunning: false).emptyKind == fallback)
        #expect(model.state(voiceOverRunning: true).emptyKind == .empty(chord: "Fn", windowWords: "30 days"))
        #expect(model.state(voiceOverRunning: false).emptyKind == fallback)
    }
}

/// The library, except that listing fails while `failing` is set.
final class FailingList: DictationsStore {
    struct Failure: Error {}
    let store: LocalStore
    let failing = Mutex(true)

    init(_ store: LocalStore) {
        self.store = store
    }

    func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
        if failing.withLock({ $0 }) { throw Failure() }
        return try await store.dictationSummaries(before: before, limit: limit)
    }
    func dictationSummary(id: String) async throws -> DictationSummary? { try await store.dictationSummary(id: id) }
    func dictation(id: String) async throws -> DictationRecord? { try await store.dictation(id: id) }
    func readSamples(recordingID: String) async throws -> [Float] {
        try await store.readSamples(recordingID: recordingID)
    }
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool {
        try await store.setDictationText(id: id, fields: fields, audioExpiresAt: audioExpiresAt)
    }
    func retryDictation(id: String, fields: DictationTextFields) async throws {
        try await store.retryDictation(id: id, fields: fields)
    }
    func restorePreviousTranscript(id: String) async throws -> Bool {
        try await store.restorePreviousTranscript(id: id)
    }
    func setAIEditUndone(id: String, _ undone: Bool) async throws { try await store.setAIEditUndone(id: id, undone) }
    func setCorrectedText(id: String, text: String?) async throws {
        try await store.setCorrectedText(id: id, text: text)
    }
    func undoReplacement(dictationID: String, ordinal: Int, at time: Date) async throws -> String? {
        try await store.undoReplacement(dictationID: dictationID, ordinal: ordinal, at: time)
    }
    func replacementMark(dictationID: String) async throws -> LocalStore.ReplacementMark? {
        try await store.replacementMark(dictationID: dictationID)
    }
    func restoreReplacements(_ mark: LocalStore.ReplacementMark) async throws -> String? {
        try await store.restoreReplacements(mark)
    }
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws {
        try await store.deleteDictation(id: id, onCommit: onCommit)
    }
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String> {
        try await store.deleteAllDictations(onCommit: onCommit)
    }
    func trashDictations(ids: [String], at time: Date) async throws -> DictationTrashResult? {
        try await store.trashDictations(ids: ids, at: time)
    }
    func trashAllDictations(at time: Date) async throws -> DictationTrashResult? {
        try await store.trashAllDictations(at: time)
    }
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult {
        try await store.undoChangeSet(id: id, at: time)
    }
}

/// The library with gated reads, so a test can act while a play reads audio or a Copy reads the record.
final class GatedReads: DictationsStore {
    let store: LocalStore
    private let gate = RetryGate()
    private let state = Mutex((closed: false, waiting: false, reads: 0, failing: false))
    private let afterDictation: @Sendable (String) async -> Void

    init(_ store: LocalStore, afterDictation: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.store = store
        self.afterDictation = afterDictation
    }

    var waiting: Bool { state.withLock { $0.waiting } }
    /// How many times a recording was read and decrypted.
    var reads: Int { state.withLock { $0.reads } }

    /// Every read fails, as a damaged or missing file does.
    func fail(_ on: Bool) { state.withLock { $0.failing = on } }

    func close() async { state.withLock { $0.closed = true } }

    func open() async {
        state.withLock { $0.closed = false }
        await gate.open()
    }

    func readSamples(recordingID: String) async throws -> [Float] {
        state.withLock { $0.reads += 1 }
        if state.withLock({ $0.failing }) { throw StoreError.invalidAudio }
        if state.withLock({ $0.closed }) {
            state.withLock { $0.waiting = true }
            await gate.wait()
        }
        return try await store.readSamples(recordingID: recordingID)
    }

    func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
        try await store.dictationSummaries(before: before, limit: limit)
    }
    func dictationSummary(id: String) async throws -> DictationSummary? { try await store.dictationSummary(id: id) }
    func dictation(id: String) async throws -> DictationRecord? {
        let record = try await store.dictation(id: id)
        await afterDictation(id)
        return record
    }
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool {
        try await store.setDictationText(id: id, fields: fields, audioExpiresAt: audioExpiresAt)
    }
    func retryDictation(id: String, fields: DictationTextFields) async throws {
        try await store.retryDictation(id: id, fields: fields)
    }
    func restorePreviousTranscript(id: String) async throws -> Bool {
        try await store.restorePreviousTranscript(id: id)
    }
    func setAIEditUndone(id: String, _ undone: Bool) async throws { try await store.setAIEditUndone(id: id, undone) }
    func setCorrectedText(id: String, text: String?) async throws {
        try await store.setCorrectedText(id: id, text: text)
    }
    func undoReplacement(dictationID: String, ordinal: Int, at time: Date) async throws -> String? {
        try await store.undoReplacement(dictationID: dictationID, ordinal: ordinal, at: time)
    }
    func replacementMark(dictationID: String) async throws -> LocalStore.ReplacementMark? {
        try await store.replacementMark(dictationID: dictationID)
    }
    func restoreReplacements(_ mark: LocalStore.ReplacementMark) async throws -> String? {
        try await store.restoreReplacements(mark)
    }
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws {
        try await store.deleteDictation(id: id, onCommit: onCommit)
    }
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String> {
        try await store.deleteAllDictations(onCommit: onCommit)
    }
    func trashDictations(ids: [String], at time: Date) async throws -> DictationTrashResult? {
        try await store.trashDictations(ids: ids, at: time)
    }
    func trashAllDictations(at time: Date) async throws -> DictationTrashResult? {
        try await store.trashAllDictations(at: time)
    }
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult {
        try await store.undoChangeSet(id: id, at: time)
    }
}

/// The library, except that deletes fail.
struct FailingStore: DictationsStore {
    struct Failure: Error {}
    let store: LocalStore

    init(_ store: LocalStore) {
        self.store = store
    }

    func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary] {
        try await store.dictationSummaries(before: before, limit: limit)
    }
    func dictationSummary(id: String) async throws -> DictationSummary? { try await store.dictationSummary(id: id) }
    func dictation(id: String) async throws -> DictationRecord? { try await store.dictation(id: id) }
    func readSamples(recordingID: String) async throws -> [Float] {
        try await store.readSamples(recordingID: recordingID)
    }
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool {
        try await store.setDictationText(id: id, fields: fields, audioExpiresAt: audioExpiresAt)
    }
    func retryDictation(id: String, fields: DictationTextFields) async throws {
        try await store.retryDictation(id: id, fields: fields)
    }
    func restorePreviousTranscript(id: String) async throws -> Bool {
        try await store.restorePreviousTranscript(id: id)
    }
    func setAIEditUndone(id: String, _ undone: Bool) async throws { try await store.setAIEditUndone(id: id, undone) }
    func setCorrectedText(id: String, text: String?) async throws {
        try await store.setCorrectedText(id: id, text: text)
    }
    func undoReplacement(dictationID: String, ordinal: Int, at time: Date) async throws -> String? {
        try await store.undoReplacement(dictationID: dictationID, ordinal: ordinal, at: time)
    }
    func replacementMark(dictationID: String) async throws -> LocalStore.ReplacementMark? {
        try await store.replacementMark(dictationID: dictationID)
    }
    func restoreReplacements(_ mark: LocalStore.ReplacementMark) async throws -> String? {
        try await store.restoreReplacements(mark)
    }
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws { throw Failure() }
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String> { throw Failure() }
    func trashDictations(ids: [String], at time: Date) async throws -> DictationTrashResult? { throw Failure() }
    func trashAllDictations(at time: Date) async throws -> DictationTrashResult? { throw Failure() }
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult { throw Failure() }
}

/// Holds callers until opened.
actor RetryGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
