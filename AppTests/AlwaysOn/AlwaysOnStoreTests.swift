import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// Always-on from scripted sound to what a person reads (add-always-on D6, D7, D9, D19): the real controller, recorder,
/// sink and transcript queue over a real encrypted library, and a final pass that hears only what that library gives
/// back. No microphone and no speech model.
@MainActor @Suite struct AlwaysOnStoreTests {
    /// A final pass that writes "heard" for each stretch of sound it is given, at that stretch's time. So a transcript
    /// says which seconds of the stored audio are sound.
    private final class HearingSpeech: MeetingSpeech {
        private struct State {
            var audio: [UUID: [Float]] = [:]
            var deaf = false
            var failures = 0
        }

        private let state = Mutex(State())

        /// The next passes find no words, as with a television's music or a slammed door.
        func findNoWords() { state.withLock { $0.deaf = true } }
        /// The next `count` passes lose the speech service.
        func fail(_ count: Int) { state.withLock { $0.failures = count } }

        func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
            #expect(request.kind == .meetingRepass && request.track == .me && request.separateSpeakers == nil)
            state.withLock { $0.audio[request.sessionID] = [] }
            return .ultra
        }

        func appendAudio(sessionID: UUID, samples: [Float]) async {
            state.withLock { $0.audio[sessionID, default: []] += samples }
        }

        func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
            LiveTranscriptUpdate(confirmed: [], volatile: "", speech: [])
        }

        func appendMeetingReference(sessionID: UUID, samples: [Float]) async {}
        func setMeetingGate(sessionID: UUID, on: Bool) async {}
        func cancelSession(sessionID: UUID) async {}

        func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript {
            let (audio, deaf, fails) = state.withLock { state -> ([Float], Bool, Bool) in
                defer { if state.failures > 0 { state.failures -= 1 } }
                return (state.audio.removeValue(forKey: sessionID) ?? [], state.deaf, state.failures > 0)
            }
            if fails { throw SpeechServiceError.engineFailed }
            var segments: [LiveTranscriptSegment] = []
            var start: Int?
            // Tenths of a second, and one past the end to close the last stretch.
            for tenth in 0...(audio.count / 1_600) {
                let from = tenth * 1_600
                let loud = audio[min(from, audio.count)..<min(from + 1_600, audio.count)].contains { abs($0) > 0.1 }
                if loud {
                    start = start ?? tenth
                } else if let first = start {
                    start = nil
                    segments.append(
                        LiveTranscriptSegment(
                            startMilliseconds: first * 100, endMilliseconds: tenth * 100, text: "heard"))
                }
            }
            return MeetingTranscript(
                segments: deaf ? [] : segments, engine: .ultra, audioMilliseconds: audio.count / 16,
                decodeMilliseconds: 1)
        }
    }

    /// One run of Halo over the library.
    @MainActor private final class Run {
        let store: LocalStore
        let microphone = ScriptedMicrophone()
        let speech = HearingSpeech()
        let rig: AlwaysOnRig
        let transcripts: AlwaysOnTranscripts
        let settings: AlwaysOnSettingsModel
        private(set) var log: [String] = []
        private let box = MeetingBox<(@Sendable (String) -> Void)?>(nil)

        /// `earlier` is the run before this one. With `transcribes` false no transcript is written, as when Halo goes
        /// away first.
        init(_ store: LocalStore, after earlier: Run? = nil, transcribes: Bool = true) {
            self.store = store
            let pass = MeetingPostPass(store: store, speech: speech)
            let box = box
            let transcripts = AlwaysOnTranscripts(
                .init(
                    library: store, transcribe: { await pass.finished($0) }, cancel: { pass.cancel($0) },
                    meetingWaits: { false }, lowPower: { false }, log: { box.value?($0) }))
            self.transcripts = transcripts
            let microphone = microphone
            let route = OutputRouteObserver(onChange: { _ in }, latency: { 0 })
            let rig = AlwaysOnRig(
                after: earlier?.rig, store: store,
                make: { rig in
                    let parts = AlwaysOnWiring.RecorderParts(
                        settings: rig.settings, microphone: microphone, speech: LoudnessSpeech(), language: { .en },
                        route: route, timebase: MachTimebase(numer: 1, denom: 1), hostNow: { ScriptedMicrophone.base })
                    return AlwaysOnWiring.recorder(
                        parts, library: store, rewrites: rig.rewrites,
                        ended: { if transcribes { transcripts.update() } })
                })
            self.rig = rig
            settings = AlwaysOnSettingsModel(settings: rig.settings, controller: { [weak rig] in rig?.controller })
            settings.library = store
            box.set { line in Task { @MainActor [weak self] in self?.log.append(line) } }
        }

        var controller: AlwaysOnController { rig.controller }

        /// Turned on, with someone who starts to speak at 4 s and stops at `end`. The conversation begins at 2 s.
        func hear(until end: Double) async {
            controller.turnOn(from: .menu)
            await rig.settle()
            microphone.play(from: 0, to: 4, speech: false)
            microphone.play(from: 4, to: end, speech: true)
        }

        /// The instant every later click and signal has.
        func now(_ seconds: Double) { rig.hostNow = ScriptedMicrophone.instant(seconds) }

        /// The conversations in `states`, oldest first.
        func conversations(_ states: [MeetingState]) async -> [String] {
            (try? await store.heardIDs(in: states)) ?? []
        }

        /// The one conversation, once its transcript is written.
        func written(_ comment: Comment? = nil) async throws -> MeetingRecord {
            #expect(await eventuallyAsync { await self.conversations([.done]).count == 1 }, comment)
            let id = try #require(await conversations(MeetingState.allCases).first)
            return try #require(try await store.meeting(id: id))
        }

        /// Its transcript, as the seconds of the conversation in which something was said.
        func words(_ id: String) async throws -> [Range<Double>] {
            try await store.meetingSegments(id: id).map { Double($0.startMs) / 1_000..<Double($0.endMs) / 1_000 }
        }
    }

    /// Waits until the open conversation has at least `seconds` on disk.
    private func sealed(_ temporary: TemporaryStore, seconds: Int) async -> Bool {
        let staging = temporary.root.appending(path: "Staging")
        return await eventually {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
            return files.contains { file in
                let path = staging.appending(path: file).path
                let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
                return (size ?? 0) >= seconds * 32_000
            }
        }
    }

    // MARK: From the first word to the last day

    @Test func aConversationIsRecordedFinishedReadAndExpires() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let run = Run(store)
        await run.hear(until: 10)
        #expect(await sealed(temporary, seconds: 5))
        let open = try #require(await run.conversations([.recording]).first)
        #expect(try await store.trashAllHeard(at: Date()).isEmpty, "An open conversation went to Trash")

        run.now(9.5)
        run.controller.turnOff(from: .menu)
        let record = try await run.written()
        #expect(record.id == open && record.origin == .heard && record.durationMs == 8_000)
        #expect(record.language == "en" && record.recordings.count == 1)
        // Two seconds of lead, then speech until the click, and silence after it.
        #expect(try await run.words(open) == [2.0..<7.5])
        #expect(try await store.meetingSegments(id: open).allSatisfy { $0.taint == .mixed })
        #expect(await eventually { run.log == ["alwaysOn conversation words=1"] })
        let audio = try await store.readSamples(recordingID: try #require(record.recordings.first).id)
        #expect(audio.count == 8 * 16_000)
        #expect(audio[(2 * 16_000)..<(7 * 16_000)].contains { abs($0) > 0.1 })
        #expect(audio[(76 * 1_600)...].allSatisfy { $0 == 0 })

        // It is listed and found as a conversation, and as nothing else.
        #expect(try await store.libraryRows(.heard).map(\.id) == [open])
        #expect(try await store.search(.heard, query: "heard") == [open])
        #expect(try await store.libraryRows(.meeting).isEmpty)
        #expect(try await store.search(.meeting, query: "heard").isEmpty)
        #expect(try await store.askItemRows(kind: .meeting, limit: 10).isEmpty)

        // The default windows: the audio for 24 hours, the words for 90 days.
        let audioLimit = try #require(record.recordings.first?.audioExpiresAt)
        let wordsLimit = try #require(record.heardExpiresAt)
        #expect(abs(audioLimit.timeIntervalSince(record.createdAt) - 86_400) < 2)
        #expect(abs(wordsLimit.timeIntervalSince(record.createdAt) - 90 * 86_400) < 2)
        try await store.runRetention(at: audioLimit.addingTimeInterval(-2))
        #expect(try await store.meeting(id: open)?.recordings.count == 1)
        try await store.runRetention(at: audioLimit)
        #expect(try await store.meeting(id: open)?.recordings.isEmpty == true)
        #expect(temporary.audioFiles().isEmpty)
        #expect(try await run.words(open) == [2.0..<7.5])
        try await store.runRetention(at: wordsLimit)
        #expect(try await store.meeting(id: open) == nil)
        #expect(try await store.search(.heard, query: "heard").isEmpty)
        await store.close()
    }

    @Test func aConversationWithoutWordsLeavesNothing() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let run = Run(temporary.store)
        run.speech.findNoWords()
        await run.hear(until: 10)
        #expect(await sealed(temporary, seconds: 5))
        run.now(10)
        run.controller.turnOff(from: .menu)
        #expect(await eventually { run.log == ["alwaysOn conversation words=0"] })
        #expect(await run.conversations(MeetingState.allCases).isEmpty)
        #expect(temporary.audioFiles().isEmpty)
        await temporary.store.close()
    }

    /// A pass that loses the speech service leaves `failed`, and nobody is there to press Retry: it is tried again by
    /// itself, twice in a run and then at the next launch, so its words are not lost with its audio.
    @Test func aFailedPassIsTriedAgain() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let run = Run(temporary.store)
        run.speech.fail(1)
        await run.hear(until: 10)
        #expect(await sealed(temporary, seconds: 5))
        run.now(10)
        run.controller.turnOff(from: .menu)
        #expect(try await run.words(run.written().id) == [2.0..<8.0])
        await temporary.store.close()

        let other = try await TemporaryStore()
        defer { other.remove() }
        let lost = Run(other.store)
        lost.speech.fail(.max)
        await lost.hear(until: 10)
        #expect(await sealed(other, seconds: 5))
        lost.now(10)
        lost.controller.turnOff(from: .menu)
        #expect(
            await eventuallyAsync { await lost.conversations([.failed]).count == 1 && lost.transcripts.running == nil })
        await lost.rig.settle()
        await other.store.close()
        let next = Run(try await other.reopened(), after: lost)
        next.transcripts.update()
        #expect(try await next.words(next.written().id) == [2.0..<8.0])
        await next.store.close()
    }

    // MARK: A crash

    /// Halo goes away while someone speaks: the library as it is on disk at that instant is what the next run opens.
    @Test func aCrashInTheMiddleKeepsTheSecondsBeforeItAndWaitsForResume() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let run = Run(temporary.store, transcribes: false)
        await run.hear(until: 12)
        #expect(await sealed(temporary, seconds: 7))
        await run.rig.settle()
        let copy = temporary.support.appending(path: "crashed", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: temporary.root, to: copy)

        let store = LocalStore(root: copy, keys: temporary.keys)
        try await store.open()
        #expect(await store.lastMeetingRecoveryBatch == nil, "Halo announced a conversation as a meeting")
        let next = Run(store, after: run)
        let waiting = await next.conversations([.processing])
        #expect(waiting.count == 1)

        // The meetings' recovery leaves it alone: only Always-on's own queue writes it (D17).
        let pass = MeetingPostPass(store: store, speech: next.speech)
        await MeetingRecovery(store: store, postPass: pass) { _, _ in Issue.record("Recovered a meeting") }.run()
        #expect(await next.conversations([.processing]) == waiting)

        next.controller.restore()
        #expect(next.controller.state == .paused([.restartNeedsResume]))
        next.transcripts.update()
        let record = try await next.written()
        let seconds = try #require(record.durationMs) / 1_000
        #expect(seconds >= 7 && seconds <= 10)
        #expect(try await next.words(record.id) == [2.0..<Double(seconds)])
        #expect(next.controller.state == .paused([.restartNeedsResume]))
        #expect(await next.conversations([.recording]).isEmpty)
        await store.close()
        run.controller.turnOff(from: .menu)
        await run.rig.settle()
        await temporary.store.close()
    }

    // MARK: A dictation

    /// A dictation while someone speaks: its seconds are silence on disk, a dictation's span says why, and the words on
    /// both sides are there.
    @Test func aDictationDuringAConversationIsSilenceInIt() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let run = Run(store)
        let id = UUID()
        await run.hear(until: 8)
        run.now(8)
        run.controller.dictationSignal(
            .keyDown(sessionID: id, uptimeNanoseconds: ScriptedMicrophone.instant(8)))
        await run.rig.settle()
        run.microphone.play(from: 8, to: 11, speech: true)
        run.now(11)
        run.controller.dictationSignal(
            .settled(sessionID: id, outcome: .cancelled, endToInsertMilliseconds: nil, engine: nil))
        await run.rig.settle()
        run.microphone.play(from: 11, to: 16, speech: true)
        #expect(await sealed(temporary, seconds: 11))
        run.now(16)
        run.controller.turnOff(from: .menu)
        let record = try await run.written()
        #expect(try await run.words(record.id) == [2.0..<6.0, 9.0..<14.0])
        #expect(record.spans.map(\.reason) == [.dictation])
        #expect(record.spans.map(\.startMs) == [6_000] && record.spans.map(\.endMs) == [9_000])
        let audio = try await store.readSamples(recordingID: try #require(record.recordings.first).id)
        #expect(audio[(6 * 16_000)..<(9 * 16_000)].allSatisfy { $0 == 0 })
        await store.close()
    }

    /// The key-down of a dictation arrives after the conversation ended and its words were written: they go, and the
    /// words beside the dictation, which the store removed with the line, come back with a new pass (D6.8).
    @Test func aLateKeyDownTakesItsWordsAndTheRestIsWrittenAgain() async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let run = Run(store)
        await run.hear(until: 12)
        #expect(await sealed(temporary, seconds: 7))
        run.now(12)
        run.controller.pause(from: .menu)
        let id = try await run.written().id
        #expect(try await run.words(id) == [2.0..<10.0])

        run.now(12.2)
        run.controller.dictationSignal(
            .keyDown(sessionID: UUID(), uptimeNanoseconds: ScriptedMicrophone.instant(9)))
        await run.rig.settle()
        #expect(await run.rig.rewrites.drain(timeout: .seconds(10)))
        #expect(await eventuallyAsync { (try? await run.words(id)) == [2.0..<7.0] })
        #expect(try await run.written().redactionGeneration == 1)
        await store.close()
    }

    // MARK: Off, Pause and Quit

    @Test(arguments: ["off", "pause", "quit"]) func aConversationEndsWithTheClick(how: String) async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        // Halo goes away before the transcript is written.
        let run = Run(temporary.store, transcribes: how != "quit")
        await run.hear(until: 10)
        #expect(await sealed(temporary, seconds: 5))
        run.now(9.5)
        switch how {
        case "off": run.controller.turnOff(from: .menu)
        case "pause": run.controller.pause(from: .menu)
        default:
            var replies = 0
            #expect(run.controller.terminate { replies += 1 } == .terminateLater)
            #expect(await eventually { replies == 1 })
            #expect(!run.rig.log.contains("alwaysOn drain timedOut=1"))
            #expect(run.rig.settings.ranCleanly && run.rig.settings.isOn)
        }
        await run.rig.settle()
        #expect(await run.conversations([.recording]).isEmpty)
        guard how == "quit" else {
            #expect(try await run.words(run.written(Comment(rawValue: how)).id) == [2.0..<7.5])
            #expect(run.controller.state == (how == "off" ? .off : .paused([.owner])))
            return await temporary.store.close()
        }

        // Everything was on disk when Halo answered: nothing is recovered, and the next run writes the words and goes on
        // recording by itself.
        #expect(await run.conversations([.processing]).count == 1)
        await temporary.store.close()
        let next = Run(try await temporary.reopened(), after: run)
        next.transcripts.update()
        next.controller.restore()
        #expect(next.controller.state == .recording)
        #expect(try await next.words(next.written().id) == [2.0..<7.5])
        next.controller.turnOff(from: .menu)
        await next.rig.settle()
        await next.store.close()
    }

    // MARK: Delete All

    /// Delete All while someone speaks ends the open conversation first, and Always-on goes on with a new one.
    @Test(arguments: [false, true]) func deleteAllTakesTheOpenConversationToo(erasing: Bool) async throws {
        let temporary = try await TemporaryStore()
        defer { temporary.remove() }
        let store = temporary.store
        let run = Run(store)
        await run.hear(until: 12)
        #expect(await sealed(temporary, seconds: 7))
        let first = try #require(await run.conversations([.recording]).first)
        run.now(12)
        if erasing { run.settings.actions.eraseAll() } else { run.settings.actions.deleteAll() }
        #expect(await eventuallyAsync { await run.conversations(MeetingState.allCases).isEmpty })
        await run.rig.settle()
        #expect(!run.settings.state.deleteAllFailed)
        #expect(try await store.trashRows().map(\.id) == (erasing ? [] : [first]))
        #expect(try await store.search(.heard, query: "heard").isEmpty)
        if erasing { #expect(await eventually { temporary.audioFiles().isEmpty }) }

        #expect(run.controller.state == .recording)
        run.microphone.play(from: 20, to: 24, speech: false)
        run.microphone.play(from: 24, to: 30, speech: true)
        #expect(await eventuallyAsync { await run.conversations([.recording]).count == 1 })
        #expect(await sealed(temporary, seconds: 5))
        run.now(30)
        run.controller.turnOff(from: .menu)
        let second = try await run.written()
        #expect(second.id != first)
        #expect(try await run.words(second.id) == [2.0..<8.0])
        await store.close()
    }
}
