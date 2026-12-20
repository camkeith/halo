import Foundation
import HaloCore
import HaloPlatform
import Testing

/// Records every history event in order (add-dictation-history D3). At `willCapture` it notes how often the fake
/// capture had started, and at `transcribed` whether the insertion world was still untouched.
@MainActor
final class HistoryRecorder {
    enum Event: Equatable {
        case willCapture(startsBefore: Int)
        case began(UUID)
        /// A chunk's first sample (the fake's chunk number) and its length.
        case audio(UUID, first: Float, count: Int)
        case transcribed(UUID, text: String, inserterUntouched: Bool)
        case settled(UUID, DictationOutcome)
        case untranscribed(UUID)
        case discarded(UUID)

        var kind: String {
            switch self {
            case .willCapture: "willCapture"
            case .began: "began"
            case .audio: "audio"
            case .transcribed: "transcribed"
            case .settled: "settled"
            case .untranscribed: "untranscribed"
            case .discarded: "discarded"
            }
        }

        var isTerminal: Bool {
            switch self {
            case .settled, .untranscribed, .discarded: true
            case .willCapture, .began, .audio, .transcribed: false
            }
        }

        var id: UUID? {
            switch self {
            case .willCapture: nil
            case .began(let id), .audio(let id, _, _), .transcribed(let id, _, _), .settled(let id, _),
                .untranscribed(let id), .discarded(let id):
                id
            }
        }
    }

    private(set) var events: [Event] = []
    private(set) var settledGroups: [UUID?] = []
    private(set) var starts: [DictationHistoryStart] = []
    var microphone: FakeMicrophone?
    var world: World?

    var sink: DictationHistorySink {
        DictationHistorySink(
            willCapture: { [weak self] in
                guard let self else { return }
                events.append(.willCapture(startsBefore: microphone?.starts ?? -1))
            },
            began: { [weak self] start in
                guard let self else { return }
                starts.append(start)
                events.append(.began(start.id))
            },
            audio: { [weak self] id, samples in
                guard let self else { return }
                events.append(.audio(id, first: samples.first ?? -1, count: samples.count))
            },
            transcribed: { [weak self] id, text in
                guard let self else { return }
                let untouched = world.map {
                    let snapshot = $0.snapshot
                    return snapshot.value.value == "Hi " && snapshot.axWrites == 0 && snapshot.events.isEmpty
                        && snapshot.clip == .user
                }
                events.append(.transcribed(id, text: text.transcript.text, inserterUntouched: untouched ?? false))
                // Cleanup ran before the hand-off, so its text comes with the raw words (add-dictation-cleanup D11).
                #expect(text.cleanedText != nil)
            },
            settledWithFieldGroup: { [weak self] id, outcome, group in
                self?.settledGroups.append(group)
                self?.events.append(.settled(id, outcome))
            },
            untranscribed: { [weak self] id in self?.events.append(.untranscribed(id)) },
            discarded: { [weak self] id in self?.events.append(.discarded(id)) })
    }

    /// The kinds in order, with each run of audio shown once.
    var shape: [String] {
        events.map(\.kind).reduce(into: []) { shape, kind in
            if kind == "audio", shape.last == "audio" { return }
            shape.append(kind)
        }
    }

    var terminals: [Event] { events.filter(\.isTerminal) }
    var audio: [Event] { events.filter { $0.kind == "audio" } }
    var chunkNumbers: [Float] { audio.compactMap { if case .audio(_, let first, _) = $0 { first } else { nil } } }

    /// Every `began` has exactly one terminal event, `transcribed` is always followed by `settled`, and nothing for a
    /// session comes after its terminal event.
    var isWellFormed: Bool {
        let ids = events.compactMap { if case .began(let id) = $0 { id } else { nil } }
        for id in ids {
            let mine = events.filter { $0.id == id }
            let terminals = mine.filter(\.isTerminal)
            guard terminals.count == 1, mine.last?.isTerminal == true else { return false }
            let transcribed = mine.filter { $0.kind == "transcribed" }.count
            switch terminals[0] {
            case .settled: if transcribed != 1 { return false }
            default: if transcribed != 0 { return false }
            }
        }
        return events.allSatisfy { $0.id == nil || ids.contains($0.id!) }
    }
}

/// The controller's history hand-off (add-dictation-history D3, task 5.2), with the existing fake capture,
/// transcriber and inserter.
@MainActor
struct DictationHistorySinkTests {
    private let recorder: HistoryRecorder
    private let rig: DictationRig

    init() {
        let recorder = HistoryRecorder()
        rig = DictationRig(history: recorder.sink)
        recorder.microphone = rig.microphone
        recorder.world = rig.world
        self.recorder = recorder
    }

    private var controller: DictationController { rig.controller }

    private func dictate(hold: Duration = .milliseconds(300)) async {
        rig.fnDown()
        #expect(await rig.waitForListening())
        #expect(await waitForSnapshotTimer())
        rig.advance(hold)
        rig.fnUp()
    }

    private func waitForSnapshotTimer() async -> Bool {
        await eventually { rig.clock.hasPendingSleep(dueIn: .milliseconds(300)) }
    }

    private func waitForTerminals(_ count: Int) async -> Bool {
        await eventually { recorder.terminals.count == count }
    }

    @Test func aPushToTalkSessionHandsOffInOrder() async {
        rig.microphone.chunks = 3
        let log = SignalLog(controller.signals())
        controller.startListening()
        await dictate()
        #expect(await waitForTerminals(1))
        let id = log.keyDowns.first
        #expect(id != nil)
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        #expect(recorder.events.first == .willCapture(startsBefore: 0))
        #expect(recorder.events[1] == .began(id!))
        #expect(recorder.chunkNumbers == [0, 1, 2])
        #expect(recorder.audio.allSatisfy { $0 == .audio(id!, first: $0.first, count: MicrophoneCapture.chunkSize) })
        #expect(recorder.events.contains(.transcribed(id!, text: "hello there", inserterUntouched: true)))
        #expect(recorder.events.last == .settled(id!, .inserted(.verified)))
        let start = recorder.starts.first
        #expect(start?.mode == .pushToTalk)
        #expect(start?.language == .en)
        #expect(start?.appName == "Notes")
        #expect(start?.bundleID == "com.apple.Notes")
        #expect(recorder.isWellFormed)
    }

    @Test func chunksReachTheSinkWhileBeginIsWaiting() async {
        rig.microphone.chunks = 20
        rig.speech.holdBegin()
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { recorder.audio.count == 20 })
        #expect(rig.speech.beginsWaiting == 1)
        #expect(rig.speech.count("begin") == 0)
        rig.speech.releaseBegin()
        controller.shortcutPressed(.toggleDictation)
        #expect(await waitForTerminals(1))
        #expect(recorder.chunkNumbers == (0..<20).map { Float($0) })
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        #expect(recorder.terminals.first?.isSettledInserted == true)
        #expect(recorder.isWellFormed)
    }

    @Test func aBeginThatFailsAfterAudioIsUntranscribed() async {
        rig.microphone.chunks = 20
        rig.speech.holdBegin()
        let log = SignalLog(controller.signals())
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { recorder.audio.count == 20 && rig.speech.beginsWaiting == 1 })
        rig.speech.releaseBegin(throwing: .noEngine(.en))
        controller.shortcutPressed(.toggleDictation)
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "untranscribed"])
        #expect(recorder.audio.count == 20)
        #expect(await eventually { log.settled.map(\.outcome) == [.failed(.noSpeechEngine)] })
        #expect(recorder.isWellFormed)
    }

    @Test func escAtOneHundredMillisecondsIsDiscarded() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { rig.speech.count("begin") == 1 })
        rig.advance(.milliseconds(100))
        rig.escape()
        #expect(await waitForTerminals(1))
        #expect(recorder.shape.filter { $0 != "audio" } == ["willCapture", "began", "discarded"])
        #expect(!recorder.shape.contains("transcribed"))
        #expect(recorder.isWellFormed)
    }

    @Test func emptyWordsAreDiscarded() async {
        rig.speech.setDefaultText("  ")
        controller.startListening()
        await dictate()
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "discarded"])
        #expect(recorder.isWellFormed)
    }

    @Test func escAtFiveHundredMillisecondsIsTranscribedThenCancelled() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        rig.advance(.milliseconds(500))
        rig.escape()
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        guard case .settled(let id, let outcome)? = recorder.terminals.first else {
            Issue.record("no settled event")
            return
        }
        #expect(outcome == .cancelled)
        #expect(recorder.settledGroups == [nil])
        #expect(controller.lastTranscript?.cancelled == true)
        #expect(controller.lastTranscript?.sessionID == id)
        #expect(recorder.isWellFormed)
    }

    @Test func aHoldingSessionIsTranscribedThenSettledWithTheHeldOutcome() async {
        controller.startListening()
        controller.shortcutPressed(.toggleDictation)
        #expect(await rig.waitForListening())
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        controller.systemWillSleep()
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        #expect(
            recorder.terminals.first?.outcome == .failed(.notInserted(.interrupted, appName: "Notes")))
        #expect(recorder.settledGroups == [nil])
        #expect(rig.world.snapshot.value.value == "Hi ")
        #expect(recorder.isWellFormed)
    }

    @Test func aHandsFreeFocusChangeIsTranscribedThenSettledHeld() async {
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitForListening())
        rig.hotkeys.press(.fnSpace)
        #expect(await rig.waitFor { if case .listening(.handsFree, _) = $0 { true } else { false } })
        rig.fnUp()
        #expect(await rig.waitForHandled(2))
        #expect(await eventually { controller.target?.app == DictationRig.notes })
        rig.frontmost = DictationRig.mail
        controller.shortcutPressed(.toggleDictation)
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        #expect(
            recorder.terminals.first?.outcome == .failed(.notInserted(.focusChanged, appName: "Notes")))
        #expect(recorder.settledGroups == [nil])
        #expect(recorder.isWellFormed)
    }

    @Test func noTextFieldSettlesCopied() async {
        rig.ax.setFocus(.noFocusedElement, pid: DictationRig.notes.pid)
        controller.startListening()
        await dictate()
        #expect(await waitForTerminals(1))
        #expect(recorder.shape == ["willCapture", "began", "audio", "transcribed", "settled"])
        guard case .failed(.copiedInstead(.noTextField, _))? = recorder.terminals.first?.outcome else {
            Issue.record("not a copied outcome")
            return
        }
        #expect(recorder.isWellFormed)
    }

    @Test func noCaptureMeansNoHistory() async {
        rig.microphoneAccess = .notDetermined
        let log = SignalLog(controller.signals())
        controller.startListening()
        rig.fnDown()
        #expect(await rig.waitFor { $0 == .failed(.microphoneUnavailable) })
        rig.fnUp()
        #expect(await eventually { log.settled.count == 1 })
        #expect(recorder.shape == ["willCapture"])
    }

    @Test func anOutcomeOnlyDecoratorStillReceivesOneSettledEvent() {
        let underlying = recorder.sink
        var decorated = underlying
        decorated.settled = { id, outcome in underlying.settled(id, outcome) }
        let id = UUID()
        decorated.settledWithFieldGroup(id, .inserted(.verified), UUID())
        #expect(recorder.terminals == [.settled(id, .inserted(.verified))])
        #expect(recorder.settledGroups == [nil])
    }

    @Test func twoVerifiedDeliveriesHandTheSameOpaqueGroupToHistory() async throws {
        controller.startListening()
        await dictate()
        try #require(await waitForTerminals(1))
        let first = try #require(recorder.settledGroups.first ?? nil)
        rig.advance(.seconds(1))
        await dictate()
        try #require(await waitForTerminals(2))
        #expect(recorder.settledGroups == [first, first])
        #expect(recorder.isWellFormed)
    }

    @Test func focusChangeDuringCleanupHandsTheFinalFieldGroupToHistory() async throws {
        controller.startListening()
        await dictate()
        try #require(await waitForTerminals(1))
        let originalGroup = try #require(recorder.settledGroups.first ?? nil)

        rig.advance(.seconds(1))
        let previousCalls = rig.cleanup.calls
        rig.speech.setDefaultText("um hello there")
        rig.cleanup.answer(.hang)
        await dictate()
        try #require(await eventually { rig.cleanup.calls > previousCalls })
        #expect(recorder.terminals.count == 1)

        rig.ax.setFocus(focus(.native, token: 2), pid: DictationRig.notes.pid)
        rig.cleanup.answer(.text("Hello there."))
        try #require(
            await eventually {
                rig.advance(.milliseconds(50))
                return recorder.terminals.count == 2
            })
        let destinationGroup = try #require(recorder.settledGroups.last ?? nil)
        #expect(destinationGroup != originalGroup)

        rig.advance(.seconds(1))
        await dictate()
        try #require(await waitForTerminals(3))
        #expect(recorder.terminals.map(\.outcome) == Array(repeating: .inserted(.verified), count: 3))
        #expect(recorder.settledGroups == [originalGroup, destinationGroup, destinationGroup])
        #expect(recorder.isWellFormed)
    }

    @Test func aRefusedPasswordFieldDictationHasNoGroupAndBreaksTheRun() async throws {
        controller.startListening()
        await dictate()
        try #require(await waitForTerminals(1))
        let before = try #require(recorder.settledGroups.first ?? nil)

        rig.advance(.seconds(1))
        let unrelatedTimer = Task { await rig.clock.sleep(for: .seconds(30)) }
        defer { unrelatedTimer.cancel() }
        try #require(await eventually { rig.clock.hasPendingSleep(dueIn: .seconds(30)) })
        let priorFocusReads = rig.ax.targetReads
        rig.fnDown()
        try #require(await rig.waitForListening())
        try #require(await waitForSnapshotTimer())
        try #require(await eventually { rig.ax.targetReads > priorFocusReads })
        rig.ax.setFocus(focus(.native, token: 2, secure: true), pid: DictationRig.notes.pid)
        rig.advance(.milliseconds(300))
        rig.fnUp()
        try #require(await waitForTerminals(2))
        #expect(recorder.settledGroups == [before])

        rig.ax.setFocus(focus(.native), pid: DictationRig.notes.pid)
        rig.advance(.seconds(1))
        await dictate()
        try #require(await waitForTerminals(3))
        #expect(recorder.terminals.map(\.kind) == ["settled", "discarded", "settled"])
        let after = try #require(recorder.settledGroups.last ?? nil)
        #expect(after != before)
        #expect(recorder.isWellFormed)
    }

    @Test func cancellationFinishingAheadOfAnOlderWriteBreaksTheRun() async throws {
        controller.startListening()
        rig.world.holdWrites()
        defer { rig.world.releaseWrites() }
        await dictate()
        try #require(await eventually { rig.world.writesWaiting == 1 })

        rig.advance(.seconds(1))
        controller.shortcutPressed(.toggleDictation)
        try #require(await rig.waitForListening())
        rig.advance(.milliseconds(500))
        rig.escape()
        try #require(await waitForTerminals(1))
        #expect(recorder.terminals.first?.outcome == .cancelled)
        #expect(recorder.settledGroups == [nil])

        rig.world.releaseWrites()
        try #require(await waitForTerminals(2))
        let older = try #require(recorder.settledGroups.last ?? nil)
        rig.advance(.seconds(1))
        await dictate()
        try #require(await waitForTerminals(3))
        let later = try #require(recorder.settledGroups.last ?? nil)
        #expect(older != later)
        #expect(recorder.terminals.map(\.id) == [recorder.starts[1].id, recorder.starts[0].id, recorder.starts[2].id])
        #expect(recorder.isWellFormed)
    }

    @Test func backToBackSessionsEachEndOnce() async {
        rig.speech.setText("first", forSession: 1)
        controller.startListening()
        await dictate()
        #expect(await waitForTerminals(1))
        rig.speech.setDefaultText("  ")
        rig.advance(.seconds(1))
        await dictate(hold: .milliseconds(100))
        #expect(await waitForTerminals(2))
        rig.advance(.seconds(1))
        await dictate()
        #expect(await waitForTerminals(3))
        #expect(recorder.starts.count == 3)
        #expect(recorder.terminals.map(\.kind) == ["settled", "discarded", "discarded"])
        #expect(recorder.isWellFormed)
    }
}

extension HistoryRecorder.Event {
    fileprivate var first: Float {
        if case .audio(_, let first, _) = self { first } else { -1 }
    }

    fileprivate var outcome: DictationOutcome? {
        if case .settled(_, let outcome) = self { outcome } else { nil }
    }

    fileprivate var isSettledInserted: Bool {
        if case .settled(_, .inserted) = self { true } else { false }
    }
}
