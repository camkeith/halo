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
            player: TranscriptPlayer(
                output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults()),
            history: nil,
            pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
            settings: temporaryHistorySettings(),
            environment: DictationsModel.Environment(
                lastTranscriptID: { [unowned tools] in tools.last?.sessionID },
                replaceLastTranscript: { [unowned tools] id, text in
                    if tools.last?.sessionID == id { tools.last?.text = text }
                },
                lastAIEditChanged: { [unowned tools] session, undone in
                    tools.tools.noteAIEdit(session, undone: undone)
                },
                lastCorrectionChanged: { [unowned tools] session, corrected in
                    tools.tools.noteCorrection(session, corrected: corrected)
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

        let command = try #require(rig.tools.aiEditCommand)
        await rig.tools.toggleAIEdit(command)
        rig.sync()
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == true)
        rig.tools.perform(.pasteLast)
        #expect(rig.inserted == [Self.raw])
        let dial = try #require(rig.openDial())
        #expect(dial.meta == .aiEdit(undone: true))
        #expect(dial.meta.text == "Paste and Copy now use your words as spoken")
        // As spoken has nothing different left to paste, so Paste and Copy have no Option-click; More offers Redo.
        #expect(dial.slots[1]?.alternate == nil)
        #expect(dial.slots[2]?.alternate == nil)
        let redoMenu = rig.tools.moreMenu()
        let redo = try #require(redoMenu.item(withTitle: "Redo AI Edit"))
        #expect(redo.toolTip == "Paste and Copy now use Halo's cleanup")
        rig.choose("Redo AI Edit", in: redoMenu)
        #expect(await eventually { rig.rig.host.aiEditMeta == .aiEdit(undone: false) })
        rig.sync()
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == false)
        #expect(rig.tools.lastAIEditUndone == false)
        rig.tools.perform(.pasteLast)
        #expect(rig.inserted == [Self.raw, Self.cleaned])
        #expect(rig.dial?.meta == .aiEdit(undone: false))
        #expect(rig.dial?.meta.text == "Paste and Copy now use Halo's cleanup")
        _ = model
    }

    @Test func aCorrectionSuspendsAIEditUntilTheCorrectionIsUndone() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store)
        let rig = rig(session: session)
        let model = await model(fixture.store, rig)
        let undo = UndoManager()
        model.undoManager = undo
        let command = try #require(rig.tools.aiEditCommand)

        await model.correct(id: DictationHistory.key(session), text: "Send the revised report.")
        #expect(rig.tools.aiEditCommand == nil)
        #expect(rig.tools.moreMenu().item(withTitle: command.title) == nil)
        await rig.tools.toggleAIEdit(command)
        #expect(rig.last?.text == "Send the revised report.")

        undo.undo()
        #expect(await eventually { rig.tools.aiEditCommand == command && rig.last?.text == Self.cleaned })
    }

    @Test func openMoreMenuCannotPasteCopyOrEditASupersedingDictation() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let opening = try await dictate(fixture.store)
        let replacement = try await dictate(fixture.store)
        let rig = rig(session: opening)
        let model = await model(fixture.store, rig)
        let toggle = rig.toggle
        var editRequests: [String] = []
        rig.toggle = { id in
            editRequests.append(id)
            return await toggle(id)
        }
        let menu = rig.tools.moreMenu()
        let paste = "Paste Last Transcript as Spoken"
        let copy = "Copy Last Transcript as Spoken"
        let undo = "Undo AI Edit"

        rig.choose(paste, in: menu)
        rig.choose(copy, in: menu)
        #expect(rig.calls == ["pasteLastAsSpoken", "copyLastAsSpoken"])
        #expect(rig.inserted == [Self.raw])
        rig.calls.removeAll()
        rig.inserted.removeAll()

        // The controller can publish new words before the dial refreshes its snapshot.
        rig.last = LastTranscript(
            text: "New words.", rawText: "um new words", language: .en, time: Date(), cancelled: false,
            sessionID: replacement)
        rig.choose(paste, in: menu)
        rig.choose(copy, in: menu)
        rig.choose(undo, in: menu)
        #expect(rig.calls.isEmpty)
        #expect(rig.inserted.isEmpty)

        // A newly opened menu still works, and only its request may reach history.
        rig.sync()
        rig.choose(undo, in: rig.tools.moreMenu())
        #expect(await eventually { rig.rig.host.aiEditMeta == .aiEdit(undone: true) })
        #expect(editRequests == [DictationHistory.key(replacement)])
        #expect(try await fixture.store.dictation(id: DictationHistory.key(opening))?.aiEditUndone == false)
        #expect(try await fixture.store.dictation(id: DictationHistory.key(replacement))?.aiEditUndone == true)
        rig.last = nil
        rig.sync()
        #expect(rig.rig.host.aiEditMeta == nil)
        _ = model
    }

    @Test(arguments: [false, true])
    func preparedStatusMenuRejectsAChangedSessionOrDirection(sameSession: Bool) async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let opening = try await dictate(fixture.store)
        let current = sameSession ? opening : try await dictate(fixture.store)
        let rig = rig(session: opening)
        let model = await model(fixture.store, rig)
        let fake = NotchMenuParityTests.FakeTools()
        let status = NotchMenuParityTests.menu(.init(transcript: rig.last), tools: fake)
        var statusTools = fake.tools
        statusTools.aiEdit = { rig.tools.aiEditCommand }
        statusTools.toggleAIEdit = rig.tools.requestAIEdit
        status.tools = statusTools
        status.refreshTools(withSubmenus: true)
        let staleRow = status.aiEditItem
        let action = try #require(staleRow.action)
        #expect(staleRow.title == "Undo AI Edit")

        if sameSession {
            // Undo from Dictations while the status menu still offers Undo.
            let undone = await model.toggleAIEdit(id: DictationHistory.key(current))
            try #require(undone == true)
        } else {
            rig.last?.sessionID = current
        }
        rig.sync()
        let toggle = rig.toggle
        var editRequests: [String] = []
        rig.toggle = { id in
            editRequests.append(id)
            return await toggle(id)
        }

        status.refreshTools()
        #expect(staleRow.title == "Undo AI Edit")
        #expect(NSApp.sendAction(action, to: staleRow.target, from: staleRow))
        status.refreshTools(withSubmenus: true)
        let freshRow = status.aiEditItem
        #expect(freshRow.title == (sameSession ? "Redo AI Edit" : "Undo AI Edit"))
        #expect(NSApp.sendAction(action, to: staleRow.target, from: staleRow))
        let freshAction = try #require(freshRow.action)
        #expect(NSApp.sendAction(freshAction, to: freshRow.target, from: freshRow))

        #expect(await eventually { rig.rig.host.aiEditMeta == .aiEdit(undone: !sameSession) })
        #expect(editRequests == [DictationHistory.key(current)])
        #expect(try await fixture.store.dictation(id: DictationHistory.key(current))?.aiEditUndone == !sameSession)
        #expect(rig.last?.text == (sameSession ? Self.cleaned : Self.raw))
        if !sameSession {
            #expect(try await fixture.store.dictation(id: DictationHistory.key(opening))?.aiEditUndone == false)
        }
    }

    @Test func tuckedStatusMenuDoesNotRestoreIneligibleTranscriptRows() {
        let rig = rig(session: UUID())
        let statusTools = NotchMenuParityTests.FakeTools()
        let status = NotchMenuParityTests.menu(.init(transcript: rig.last), tools: statusTools)
        rig.statusItemHidden = true
        rig.statusMenu = status.menu
        rig.rig.update { $0.lastTranscriptDisposition = .passwordField }

        let menu = rig.tools.moreMenu()
        #expect(menu.item(withTitle: "Paste Last Transcript as Spoken") == nil)
        #expect(menu.item(withTitle: "Copy Last Transcript as Spoken") == nil)
        #expect(menu.item(withTitle: "Undo AI Edit") == nil)
        #expect(menu.item(withTitle: "Quit Halo") != nil)
    }

    @Test func undoDoesNotConfirmOverASupersedingDictation() async throws {
        let opening = UUID()
        let replacement = UUID()
        let rig = rig(session: opening)
        rig.toggle = { [unowned rig] id in
            #expect(id == DictationHistory.key(opening))
            await Task.yield()
            rig.last = LastTranscript(
                text: "New words.", language: .en, time: Date(), cancelled: false, sessionID: replacement)
            rig.sync()
            return true
        }

        let command = try #require(rig.tools.aiEditCommand)
        await rig.tools.toggleAIEdit(command)

        #expect(rig.rig.host.aiEditMeta == nil)
        #expect(rig.tools.aiEdit == nil)
    }

    /// Paste as Spoken is the Option-click of Paste, Copy as Spoken of Copy (add-notch-meetings D9).
    @Test func optionClickPastesTheRawWordsWithoutTouchingTheStore() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let session = try await dictate(fixture.store)
        let rig = rig(session: session)
        let model = await model(fixture.store, rig)
        let dial = try #require(rig.openDial())
        #expect(dial.slots[3] == nil)
        let paste = try #require(dial.slots[1])
        let copy = try #require(dial.slots[2])
        #expect(paste.id == .paste)
        #expect(paste.alternate == .pasteLastAsSpoken)
        #expect(copy.alternate == .copyLastAsSpoken)
        #expect(paste.caption.hasSuffix(DialCatalog.spokenHint))
        rig.tools.perform(try #require(paste.alternate))
        rig.tools.perform(try #require(copy.alternate))
        #expect(rig.inserted == [Self.raw])
        #expect(rig.calls == ["pasteLastAsSpoken", "copyLastAsSpoken"])
        #expect(try await fixture.store.dictation(id: DictationHistory.key(session))?.aiEditUndone == false)
        #expect(rig.last?.text == Self.cleaned)
        _ = model
    }
}
