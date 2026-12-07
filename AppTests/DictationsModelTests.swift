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

    let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-dictations-tests-\(UUID().uuidString)"))
    let last = LastTranscriptLink()

    func makeModel(_ store: LocalStore, speech: DictationTranscriber) async -> DictationsModel {
        let last = last
        let model = DictationsModel(
            retry: DictationRetry(speech: speech, status: { Self.status }),
            player: DictationPlayer(output: DictationPlayerTests.FakeOutput(), clock: TestClock()), history: nil,
            pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                lastTranscriptID: { last.id }, replaceLastTranscript: { last.replaced.append(($0, $1)) },
                clock: { Self.clock }))
        await model.attach(store)
        return model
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

    @Test func dictationsAreGroupedNewestFirstAndSearchable() async throws {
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

        await model.search("violet")
        #expect(model.state.orderedIDs == [ids[2]])
        await model.search("no-such-word")
        #expect(model.state.emptyKind == .noMatches("no-such-word"))
        await model.search("")
        #expect(model.state.orderedIDs.count == 5)
    }

    @Test func copyWritesTheShownTextWithoutMarkers() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "send the report today", minutesAgo: 5))
        let model = await makeModel(fixture.store, speech: ScriptedSpeech([]).transcriber)
        await model.copy(id: id)
        #expect(pasteboard.string(forType: .string) == "send the report today")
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

    @Test func aFailedRetryLeavesTheTextAndSaysSo() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let id = DictationHistory.key(try await dictate(fixture.store, "zebra quartz", minutesAgo: 5))
        let model = await makeModel(
            fixture.store, speech: ScriptedSpeech([.failure(.engineFailed(description: "test"))]).transcriber)
        await model.retry(id: id, engine: "appleSpeech")
        #expect(model.state.detail?.shownText == "zebra quartz")
        #expect(model.state.detail?.failureLine == "Couldn't transcribe with Apple Speech. The text is unchanged.")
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
        #expect(model.state.detail?.retry == nil)
        #expect(model.state.detail?.delete == false)
        #expect(model.state.sections.first?.rows.first?.menu.contains(.delete) == false)
        await gate.open()
        await run.value
        #expect(model.state.detail?.progress == nil)
        #expect(model.state.detail?.shownText == "violet harbor")
    }

    @Test func chordFollowsTheGlobeKey() {
        #expect(DictationsModel.chordName(key: .fn, globeFree: true) == "Fn")
        #expect(DictationsModel.chordName(key: .fn, globeFree: false) == "Control and Option")
        #expect(DictationsModel.chordName(key: .rightOption, globeFree: true) == "Right Option")
    }

    @Test func searchWordsAreQuotedForFullTextSearch() {
        #expect(DictationsModel.ftsQuery("don't stop") == "\"don't\"* \"stop\"*")
        #expect(DictationsModel.ftsQuery("a\"b") == "\"a\"\"b\"*")
    }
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
