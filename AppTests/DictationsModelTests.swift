import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Synchronization
import Testing

@testable import Halo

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

    final class CaptureFlag {
        var on = true
    }

    /// What the model announced to VoiceOver, in order.
    final class Spoken {
        var lines: [String] = []
    }

    let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-dictations-tests-\(UUID().uuidString)"))
    let last = LastTranscriptLink()
    let spoken = Spoken()

    func makeModel(
        _ store: any DictationsStore, speech: DictationTranscriber, settings: DictationHistorySettings? = nil,
        history: DictationHistory? = nil, player: DictationPlayer? = nil,
        isCapturing: @escaping @MainActor () -> Bool = { false }, cleanup: DictationRetryCleanup? = nil
    ) async -> DictationsModel {
        let last = last
        let spoken = spoken
        let model = DictationsModel(
            retry: DictationRetry(speech: speech, status: { Self.status }),
            player: player ?? DictationPlayer(output: DictationPlayerTests.FakeOutput(), clock: TestClock()),
            history: history,
            pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: settings ?? temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                lastTranscriptID: { last.id }, replaceLastTranscript: { last.replaced.append(($0, $1)) },
                isCapturing: isCapturing, clock: { Self.clock }, announce: { spoken.lines.append($0) }),
            cleanup: cleanup)
        await model.attach(store)
        return model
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
        _ store: LocalStore, _ raw: String, cleaned: String? = nil, minutesAgo: Double
    ) async throws -> UUID {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Self.now.addingTimeInterval(-minutesAgo * 60), language: "en", mode: "pushToTalk",
            appName: "Notes", bundleID: nil, expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: raw, cleanedText: cleaned, engine: SpeechEngineID.ultra.rawValue, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: 210))
        return id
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
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        let state = model.state
        #expect(state.sections.map(\.title) == ["Today", "Yesterday"])
        #expect(state.sections.map(\.rows.count) == [3, 2])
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

    @Test func deleteRemovesTheRowAndItsAudio() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let keep = DictationHistory.key(try await dictate(fixture.store, "keep this", minutesAgo: 10))
        let gone = DictationHistory.key(try await dictate(fixture.store, "delete this", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        #expect(fixture.audioFiles().count == 2)
        await model.delete(id: gone)
        #expect(model.state.orderedIDs == [keep])
        #expect(fixture.audioFiles().count == 1)
        #expect(try await fixture.store.dictation(id: gone) == nil)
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
        #expect(await eventually { model.state.detail?.progress != nil })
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
        let history = DictationHistory(settings: temporaryHistorySettings(), stopPlayback: {})
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber, history: history)
        model.start()
        #expect(model.state.detail?.transcribe == "Transcribe")
        var shown = false
        let deadline = ContinuousClock.now + timingBudget(.seconds(2))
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

    /// D8: replay never starts into a live recording, nor after the selection moved while the audio was read.
    @Test func playIsDroppedWhenCapturingOrTheSelectionMoved() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        let newer = DictationHistory.key(try await dictate(fixture.store, "newer words", minutesAgo: 5))
        let output = DictationPlayerTests.FakeOutput()
        let player = DictationPlayer(output: output, clock: TestClock())
        let capturing = CaptureFlag()
        let gated = GatedReads(fixture.store)
        let model = await makeModel(
            gated, speech: ScriptedSpeech([]).transcriber, player: player, isCapturing: { capturing.on })
        #expect(model.state.selection == newer)
        await model.play(id: newer)
        #expect(player.loadedID == nil)

        capturing.on = false
        await gated.close()
        let play = Task { await model.play(id: newer) }
        #expect(await eventually { gated.waiting })
        await model.select(id: older)
        await gated.open()
        await play.value
        #expect(player.loadedID == nil)
        #expect(!output.calls.contains("play"))

        await model.play(id: older)
        #expect(player.loadedID == older)
    }

    @Test func aFailedDeleteSaysSo() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "send the report today", minutesAgo: 5))
        let model = await makeModel(FailingStore(fixture.store), speech: ScriptedSpeech([]).transcriber)
        await model.delete(id: id)
        #expect(model.state.detail?.failureLine == DictationsCopy.deleteFailed)
        #expect(spoken.lines == [DictationsCopy.deleteFailed])
        #expect(try await fixture.store.dictation(id: id) != nil)
        #expect(await model.deleteAll() == .failed)
    }

    @Test func chordFollowsTheGlobeKey() {
        #expect(DictationsModel.chordName(key: .fn, globeFree: true) == "Fn")
        #expect(DictationsModel.chordName(key: .fn, globeFree: false) == "Control and Option")
        #expect(DictationsModel.chordName(key: .rightOption, globeFree: true) == "Right Option")
    }
}

/// The library with gated reads, so a test can act while a play reads audio or a Copy reads the record.
final class GatedReads: DictationsStore {
    let store: LocalStore
    private let gate = RetryGate()
    private let state = Mutex((closed: false, waiting: false))
    private let afterDictation: @Sendable (String) async -> Void

    init(_ store: LocalStore, afterDictation: @escaping @Sendable (String) async -> Void = { _ in }) {
        self.store = store
        self.afterDictation = afterDictation
    }

    var waiting: Bool { state.withLock { $0.waiting } }

    func close() async { state.withLock { $0.closed = true } }

    func open() async {
        state.withLock { $0.closed = false }
        await gate.open()
    }

    func readSamples(recordingID: String) async throws -> [Float] {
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
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws {
        try await store.deleteDictation(id: id, onCommit: onCommit)
    }
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String> {
        try await store.deleteAllDictations(onCommit: onCommit)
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
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws { throw Failure() }
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String> { throw Failure() }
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
