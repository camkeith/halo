import AppKit
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Paste as Spoken in slot 4 and Undo AI Edit in More (improve-notch-island D13, task 10.2), over a real temporary
/// library: Undo changes what Paste and Copy use and the dial says so; slot 4 pastes the raw words and never
/// touches the store.
@MainActor @Suite struct UndoAIEditFromNotchTests {
    private static let raw = "um send the the report today"
    private static let cleaned = "Send the report today."

    private let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-notch-tests-\(UUID().uuidString)"))

    private func dictate(_ store: LocalStore) async throws -> UUID {
        let id = UUID()
        try await store.beginDictationJournal(
            id: id, createdAt: Date(), language: "en", mode: "pushToTalk", appName: "Mail", bundleID: nil,
            expiresAt: nil, audioExpiresAt: nil)
        try await store.appendJournal(id: id, samples: historySamples(16_000))
        try await store.finishDictationJournal(
            id: id,
            text: DictationTextFields(
                rawText: Self.raw, cleanedText: Self.cleaned, engine: SpeechEngineID.ultra.rawValue, language: "en",
                audioMilliseconds: 1_000, decodeMilliseconds: 210))
        return id
    }

    /// A Dictations model on the store whose last transcript is the rig's, as the App wires it.
    private func model(_ store: LocalStore, _ tools: NotchToolsRig) async -> DictationsModel {
        let model = DictationsModel(
            retry: DictationRetry(
                speech: ScriptedSpeech([]).transcriber,
                status: { SpeechServiceStatus(engines: [.ultra: .ready], appleLanguages: [.en]) }),
            player: DictationPlayer(output: DictationPlayerTests.FakeOutput(), clock: TestClock()), history: nil,
            pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                lastTranscriptID: { [unowned tools] in tools.last?.sessionID },
                replaceLastTranscript: { [unowned tools] id, text in
                    if tools.last?.sessionID == id { tools.last?.text = text }
                },
                lastAIEditChanged: { [unowned tools] session, undone in
                    tools.tools.noteAIEdit(session, undone: undone)
                }))
        await model.attach(store)
        tools.toggle = { id in await model.toggleAIEdit(id: id) }
        return model
    }

    private func rig(session: UUID) -> NotchToolsRig {
        let rig = NotchToolsRig()
        rig.last = LastTranscript(
            text: Self.cleaned, rawText: Self.raw, language: .en, time: Date(), cancelled: false, sessionID: session)
        rig.sync()
        return rig
    }

    @Test func undoMakesPasteUseTheRawWordsAndTheDialConfirmsIt() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store)
        let rig = rig(session: session)
        let model = await model(fixture.store, rig)
        // Before: More offers Undo AI Edit, with its effect in the help tag.
        let before = try #require(rig.tools.moreMenu().item(withTitle: "Undo AI Edit"))
        #expect(before.toolTip == "Paste and Copy now use your words as spoken")

        await rig.tools.toggleAIEdit()
        rig.sync()
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == true)
        rig.tools.perform(.pasteLast)
        #expect(rig.inserted == [Self.raw])
        let dial = try #require(rig.openDial())
        #expect(dial.meta == .aiEdit(undone: true))
        #expect(dial.meta.text == "Paste and Copy now use your words as spoken")
        // Paste as Spoken has nothing different left to paste; More offers Redo.
        #expect(dial.slots[3] == nil)
        #expect(rig.tools.moreMenu().item(withTitle: "Redo AI Edit") != nil)

        await rig.tools.toggleAIEdit()
        rig.sync()
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == false)
        #expect(rig.tools.lastAIEditUndone == false)
        rig.tools.perform(.pasteLast)
        #expect(rig.inserted == [Self.raw, Self.cleaned])
        #expect(rig.dial?.meta == .aiEdit(undone: false))
        #expect(rig.dial?.meta.text == "Paste and Copy now use Halo's cleanup")
        _ = model
    }

    @Test func slotFourPastesTheRawWordsWithoutTouchingTheStore() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store)
        let rig = rig(session: session)
        let model = await model(fixture.store, rig)
        let dial = try #require(rig.openDial())
        let slot = try #require(dial.slots[3])
        #expect(slot.id == .pasteSpoken)
        #expect(slot.action == .pasteLastAsSpoken)
        #expect(slot.alternate == .copyLastAsSpoken)
        rig.tools.perform(slot.action)
        rig.tools.perform(try #require(slot.alternate))
        #expect(rig.inserted == [Self.raw])
        #expect(rig.calls == ["pasteLastAsSpoken", "copyLastAsSpoken"])
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == false)
        #expect(rig.last?.text == Self.cleaned)
        _ = model
    }
}
