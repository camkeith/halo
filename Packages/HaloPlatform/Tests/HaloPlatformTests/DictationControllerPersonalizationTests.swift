import Carbon.HIToolbox
import Foundation
import HaloCore
import HaloPlatform
import Testing

/// Personalization through the whole controller (add-personalization D1, D6, D8, D9), in the controller's suite.
extension DictationControllerTests {
    static let siobhan = AppGlossary(
        glossary: Glossary(entries: [
            GlossaryEntry(canonical: "Siobhan", aliases: [GlossaryAlias(text: "Shivon", source: .manual)])
        ]),
        termWords: CommonWords(notCommon: ["siobhan"]))

    /// One push-to-talk dictation, waited until it settled. `whileHeld` runs before the key is released.
    @MainActor static func dictate(_ rig: DictationRig, whileHeld: () async -> Void = {}) async {
        let settled = rig.controller.lastOutcomeDate
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        await whileHeld()
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { rig.controller.lastOutcomeDate != settled })
        rig.advance(.seconds(2))
    }

    @MainActor static func started(_ configure: (DictationRig) -> Void = { _ in }) -> DictationRig {
        let rig = DictationRig()
        configure(rig)
        rig.controller.startListening()
        return rig
    }

    /// An untrusted target gets only cleanup's caret context (D5's conditions), and no read with cleanup off.
    @Test func anUntrustedTargetReadsOnlyTheCaretContext() async {
        let rig = Self.started { $0.trusted = false }
        await Self.dictate(rig)
        #expect(await eventually { rig.controller.lastPersonalization != nil })
        #expect(rig.ax.contextReads.map(\.options) == [ContextReadOptions(caret: true)])
        #expect(rig.world.snapshot.value.value == "Hi hello there")

        rig.cleanupSettings.enabled = false
        await Self.dictate(rig)
        #expect(await eventually { rig.controller.lastPersonalization?.contextRead == false })
        #expect(rig.ax.contextReads.count == 1)
        #expect(rig.controller.lastPersonalization?.doneFields.contains("axReads=0") == true)
    }

    @Test func aSecureFieldMakesNoContextRead() async {
        let rig = Self.started { $0.ax.setFocus(focus(.native, secure: true), pid: DictationRig.notes.pid) }
        rig.fnDown()
        #expect(await rig.waitFor { $0 == .failed(.notInserted(.secureField, appName: nil)) })
        #expect(await eventually { rig.controller.lastPersonalization != nil })
        #expect(rig.ax.contextReads.isEmpty)
        #expect(rig.controller.lastPersonalization?.contextRead == false)
        rig.fnUp()
    }

    @Test func aTerminalMakesNoContextRead() async {
        let rig = Self.started { rig in
            rig.frontmost = Self.terminal
            rig.ax.setFocus(focus(.terminal), pid: Self.terminal.pid)
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.controller.lastPersonalization != nil })
        #expect(rig.ax.contextReads.isEmpty)
    }

    /// A browser's own fields (the address bar, outside any web page) are never read; its web fields are.
    @Test func aBrowserAddressBarMakesNoContextRead() async {
        let safari = FrontmostApp(pid: 505, bundleID: "com.apple.Safari", name: "Safari", bundleURL: nil)
        let rig = Self.started { rig in
            rig.frontmost = safari
            rig.ax.setFocus(focus(.native, token: 11, window: 500), pid: safari.pid)
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.controller.lastPersonalization != nil })
        #expect(rig.ax.contextReads.isEmpty)

        rig.ax.setFocus(focus(.web, token: 12, window: 500), pid: safari.pid)
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 1 })
    }

    @Test func aTrustedTargetMakesOneContextReadPerSession() async {
        let rig = Self.started()
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 1 })
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(await eventually { rig.controller.lastPersonalization?.contextRead == true })
        #expect(rig.controller.lastPersonalization?.doneFields.contains("axReads=1") == true)
        let read = rig.ax.contextReads[0]
        #expect(read.token == ElementToken(rawValue: 1))
        #expect(read.window == ElementToken(rawValue: 100))
        // Notes is not a messaging app: no thread walk.
        #expect(read.options == ContextReadOptions(caret: true, around: true, screenNames: true))
    }

    @Test func screenNamesOffRequestsNoTitleOrThread() async {
        let rig = Self.started { rig in
            rig.frontmost = DictationRig.mail
            rig.personalization.screenNames = false
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 1 })
        #expect(rig.ax.contextReads.first?.options == ContextReadOptions(caret: true, around: true))

        // With both learning switches off only cleanup's caret context is read.
        rig.personalization.learn = false
        await Self.dictate(rig)
        #expect(await eventually { rig.ax.contextReads.count == 2 })
        #expect(rig.ax.contextReads.last?.options == ContextReadOptions(caret: true))
    }

    @Test func theVocabularyIsSentBeforeFinish() async throws {
        let rig = Self.started { $0.appGlossary = Self.siobhan }
        // The context read and the begin reply both land while the key is held.
        await Self.dictate(rig) { #expect(await eventually { rig.speech.count("vocabulary") == 1 }) }
        #expect(await eventually { rig.speech.count("finish ") == 1 })
        let log = rig.speech.log
        let vocabulary = try #require(log.firstIndex(of: "vocabulary 1"))
        let finish = try #require(log.firstIndex(of: "finishStart 1"))
        #expect(vocabulary < finish)
        #expect(rig.speech.count("vocabulary") == 1)
        #expect(rig.speech.vocabularies.map(\.terms) == [[BoostTerm(text: "Siobhan", aliases: ["Shivon"])]])
        #expect(await eventually { rig.controller.lastPersonalization?.boosted == 1 })
    }

    @Test func theVocabularyIsNeverSentAfterKeyUp() async {
        let rig = Self.started { $0.appGlossary = Self.siobhan }
        rig.speech.holdBegin()
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.clock.sleepers == 3 })
        #expect(await eventually { rig.ax.contextReads.count == 1 })
        rig.advance(.milliseconds(300))
        rig.fnUp()
        #expect(await eventually { rig.speech.beginsWaiting == 1 })
        rig.speech.releaseBegin()
        #expect(await eventually { rig.speech.count("finish ") == 1 })
        #expect(rig.speech.count("vocabulary") == 0)
    }

    @Test func aGermanSessionSendsNoVocabulary() async {
        let rig = Self.started { rig in
            rig.appGlossary = Self.siobhan
            rig.settings.language = .de
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.speech.count("finish ") == 1 })
        #expect(rig.speech.count("vocabulary") == 0)
    }

    @Test func theInsertedTextHasTheDictionarySpelling() async {
        let rig = Self.started { rig in
            rig.appGlossary = Self.siobhan
            rig.speech.setDefaultText("send it to Shivon")
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.world.snapshot.value.value == "Hi send it to Siobhan" })
        #expect(rig.controller.lastTranscript?.text == "send it to Siobhan")
        #expect(await eventually { rig.controller.lastPersonalization?.snapHits == 1 })
    }

    @Test func aNameInTheThreadSpellsTheDictation() async {
        let rig = Self.started { rig in
            rig.frontmost = DictationRig.mail
            rig.ax.setContext(ContextRead(thread: ["Oluwaseun: sounds good"]))
            rig.speech.setDefaultText("thanks Oluwasean")
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.world.snapshot.value.value == "Hi thanks Oluwaseun" })
        #expect(
            rig.ax.contextReads.first?.options
                == ContextReadOptions(caret: true, around: true, screenNames: true, thread: true))
        // The name is used for this dictation only: nothing is written and the next key-down starts from the app
        // glossary again.
        #expect(rig.appGlossary.glossary.isEmpty)
        #expect(rig.speech.count("vocabulary") == 0)
    }

    @Test func historyReceivesTheReplacementsAndTheRawText() async {
        let recorder = TranscribedRecorder()
        let rig = DictationRig(history: recorder.sink)
        rig.appGlossary = Self.siobhan
        rig.speech.setDefaultText("send it to Shivon")
        rig.controller.startListening()
        await Self.dictate(rig)
        #expect(await eventually { recorder.texts.count == 1 })
        let text = recorder.texts.first
        #expect(text?.transcript.text == "send it to Shivon")
        #expect(text?.rawText == "send it to Siobhan")
        #expect(
            text?.replacements == [
                LoggedReplacement(
                    original: "Shivon", replacement: "Siobhan", kind: .alias, source: .dictionary, occurrence: 0)
            ])
    }

    @Test func aTwoLineSnippetReachesATerminalOnOneLineWithoutReturn() async {
        let rig = Self.started { rig in
            rig.frontmost = Self.terminal
            rig.ax.setFocus(focus(.terminal), pid: Self.terminal.pid)
            rig.snippetSet = SnippetSet([Snippet(trigger: "my sig", expansion: "line one\nline two")])
            rig.speech.setDefaultText("my sig")
        }
        await Self.dictate(rig)
        #expect(await eventually { rig.world.snapshot.targetGot != nil })
        #expect(rig.world.snapshot.targetGot == .promise("line one line two"))
        #expect(!rig.world.snapshot.events.contains { $0.keyCode == Int64(kVK_Return) })
        #expect(await eventually { rig.controller.lastPersonalization?.snippets == 1 })
    }
}

/// Collects `transcribed` events.
@MainActor final class TranscribedRecorder {
    private(set) var texts: [DictationHistoryText] = []

    var sink: DictationHistorySink {
        DictationHistorySink(
            willCapture: {}, began: { _ in }, audio: { _, _ in },
            transcribed: { [weak self] _, text in self?.texts.append(text) }, settled: { _, _ in },
            untranscribed: { _ in }, discarded: { _ in })
    }
}
