import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Synchronization
import Testing

@testable import Halo

/// A speech service for word timing passes: counts sessions by kind, returns fixed word times, and can hold a pass in
/// `finish` until released or cancelled.
final class TimingSpeech: Sendable {
    struct State {
        var timingBegins = 0
        var otherBegins = 0
        var cancels = 0
        var hold = false
    }

    let state = Mutex(State())
    let words: [TranscriptWord]

    init(words: [TranscriptWord]) {
        self.words = words
    }

    var timingBegins: Int { state.withLock { $0.timingBegins } }
    var cancels: Int { state.withLock { $0.cancels } }

    func hold(_ on: Bool) { state.withLock { $0.hold = on } }

    var transcriber: DictationTranscriber {
        DictationTranscriber(
            prewarm: { _, _ in },
            begin: { request in
                self.state.withLock {
                    if request.wordTimes { $0.timingBegins += 1 } else { $0.otherBegins += 1 }
                }
                return request.preferredEngine ?? .ultra
            },
            append: { _, _ in },
            finish: { _ in
                while self.state.withLock({ $0.hold }), !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(2))
                }
                return Transcript(
                    text: self.words.map(\.text).joined(separator: " "), engine: .ultra, language: .en, mode: .batch,
                    audioMilliseconds: 1_000, decodeMilliseconds: 12, words: self.words)
            },
            cancel: { _ in self.state.withLock { $0.cancels += 1 } })
    }
}

/// The word timing pass in the Dictations detail (add-transcript-player D5, D6, D9): the 300 ms dwell on an injected
/// clock, Play, captures, hiding, delete, Undo AI Edit and provenance; never the real speech service.
extension DictationsModelTests {
    static func timed(_ pairs: [(String, Int, Int)]) -> [TranscriptWord] {
        pairs.map { TranscriptWord(text: $0.0, startMilliseconds: $0.1, endMilliseconds: $0.2) }
    }

    static let violetHarbor = timed([("violet", 100, 450), ("harbor", 500, 900)])

    func timingPlayer() -> TranscriptPlayer {
        TranscriptPlayer(output: TranscriptPlayerTests.FakeOutput(), clock: TestClock(), defaults: temporaryDefaults())
    }

    func recordingID(_ store: LocalStore, _ key: String) async throws -> String {
        try #require(try await store.dictation(id: key)?.recordingID)
    }

    @Test func arrowingThroughFiveDictationsStartsNoPassAndTheSixthStartsOne() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        var keys: [String] = []
        for minutes in stride(from: 10.0, through: 60, by: 10) {
            keys.append(DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: minutes)))
        }
        let dwell = TestClock()
        let speech = TimingSpeech(words: Self.violetHarbor)
        let player = timingPlayer()
        let model = await makeModel(fixture.store, speech: speech.transcriber, player: player, dwellClock: dwell)
        #expect(model.state.selection == keys[0])
        for key in keys {
            if model.state.selection != key { await model.select(id: key) }
            #expect(await eventually { player.loadedID == key && dwell.sleepers == 1 })
            // Each detail is shown for less than the dwell before the next arrow.
            if key != keys.last { dwell.advance(by: .milliseconds(250)) }
        }
        #expect(model.timingPassesStarted == 0)
        #expect(speech.timingBegins == 0)
        dwell.advance(by: DictationsModel.timingDwell)
        #expect(await eventually { model.timingPassesStarted == 1 })
        #expect(await eventually { player.timeline?.isUsable == true })
        #expect(speech.timingBegins == 1)
    }

    @Test func playBeforeTheDwellStartsThePassAtOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let dwell = TestClock()
        let speech = TimingSpeech(words: Self.violetHarbor)
        let player = timingPlayer()
        let model = await makeModel(fixture.store, speech: speech.transcriber, player: player, dwellClock: dwell)
        #expect(await eventually { player.loadedID == key && dwell.sleepers == 1 })
        await model.play(id: key)
        #expect(model.timingPassesStarted == 1)
        #expect(await eventually { player.timeline?.isUsable == true })
        #expect(speech.timingBegins == 1)
    }

    @Test func noPassStartsWhileCapturingAndItStartsWhenTheDictationSettles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let dwell = TestClock()
        let speech = TimingSpeech(words: Self.violetHarbor)
        let player = timingPlayer()
        let capturing = CaptureFlag()
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, isCapturing: { capturing.on },
            dwellClock: dwell)
        #expect(await eventually { player.loadedID == key && dwell.sleepers == 1 })
        dwell.advance(by: DictationsModel.timingDwell)
        #expect(await eventually { model.timingWaitsForSettle })
        #expect(model.timingPassesStarted == 0)
        #expect(speech.timingBegins == 0)
        capturing.on = false
        model.captureDidSettle()
        #expect(model.timingPassesStarted == 1)
        #expect(await eventually { player.timeline?.isUsable == true })
    }

    @Test func aCaptureCancelsARunningPassAndAsksAgainAfterItSettles() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let recording = try await recordingID(fixture.store, key)
        let speech = TimingSpeech(words: Self.violetHarbor)
        speech.hold(true)
        let player = timingPlayer()
        let capturing = CaptureFlag()
        capturing.on = false
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, isCapturing: { capturing.on },
            dwellClock: TestClock())
        #expect(await eventually { player.loadedID == key })
        await model.play(id: key)
        #expect(player.isPlaying)
        // Play starts the pass at once, even while the envelope is still being computed (the dwell never fires here).
        #expect(model.timingPassesStarted == 1)
        #expect(await eventually { speech.timingBegins == 1 })

        capturing.on = true
        model.captureWillStart()
        #expect(!player.isPlaying)
        #expect(player.loadedID == key)
        #expect(model.timingWaitsForSettle)
        #expect(await eventually { speech.cancels >= 1 })
        speech.hold(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.hasWordTimes(recordingID: recording))

        capturing.on = false
        model.captureDidSettle()
        #expect(await eventually { speech.timingBegins == 2 })
        #expect(await eventually { model.hasWordTimes(recordingID: recording) })
        #expect(player.timeline?.isUsable == true)
    }

    @Test func hidingTheDictationCancelsARunningPassAndCachesNothing() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        let newer = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let recording = try await recordingID(fixture.store, newer)
        let speech = TimingSpeech(words: Self.violetHarbor)
        speech.hold(true)
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == newer })
        await model.play(id: newer)
        #expect(await eventually { speech.timingBegins == 1 })
        await model.select(id: older)
        #expect(await eventually { speech.cancels >= 1 })
        speech.hold(false)
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.hasWordTimes(recordingID: recording))
        #expect(model.timingPassesStarted == 1)
    }

    @Test func deleteUnloadsAndClearsTheCachedWordTimes() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let recording = try await recordingID(fixture.store, key)
        let speech = TimingSpeech(words: Self.violetHarbor)
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == key })
        await model.play(id: key)
        #expect(model.timingPassesStarted == 1)
        #expect(await eventually { model.hasWordTimes(recordingID: recording) })
        await model.delete(id: key)
        #expect(player.loadedID == nil)
        #expect(!model.hasWordTimes(recordingID: recording))
    }

    @Test func undoAIEditRealignsWithoutAPass() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(
            try await dictate(fixture.store, "um violet harbor", cleaned: "Violet harbor.", minutesAgo: 5))
        let speech = TimingSpeech(words: Self.timed([("um", 0, 200), ("violet", 300, 650), ("harbor", 700, 1_000)]))
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == key })
        await model.play(id: key)
        #expect(await eventually { player.timeline?.entries.map(\.text) == ["Violet", "harbor"] })
        await model.toggleAIEdit(id: key)
        #expect(await eventually { player.timeline?.entries.map(\.text) == ["um", "violet", "harbor"] })
        #expect(player.timeline?.entries.first?.startMilliseconds == 0)
        #expect(model.timingPassesStarted == 1)
        #expect(speech.timingBegins == 1)
    }

    @Test func eachDetailOpenReadsItsRecordingOnce() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let older = DictationHistory.key(try await dictate(fixture.store, "older words", minutesAgo: 10))
        let newer = DictationHistory.key(
            try await dictate(fixture.store, "um violet harbor", cleaned: "Violet harbor.", minutesAgo: 5))
        let gated = GatedReads(fixture.store)
        let speech = TimingSpeech(words: Self.violetHarbor)
        let player = timingPlayer()
        let model = await makeModel(gated, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == newer })
        await model.play(id: newer)
        await model.toggleAIEdit(id: newer)
        model.skipPlayback(by: 1)
        #expect(gated.reads == 1)
        await model.select(id: older)
        #expect(await eventually { player.loadedID == older })
        await model.select(id: newer)
        #expect(await eventually { player.loadedID == newer })
        #expect(gated.reads == 3)
    }

    @Test func aSnippetFollowsByProvenance() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let snippet = StoredReplacement(
            original: "sign off", replacement: "Best regards, Cam", occurrence: 0, kind: .snippet, source: .snippet)
        let key = DictationHistory.key(
            try await dictate(
                fixture.store, "sign off", cleaned: "Best regards, Cam", minutesAgo: 5, replacements: [snippet]))
        let speech = TimingSpeech(words: Self.timed([("sign", 0, 300), ("off", 320, 600)]))
        let player = timingPlayer()
        let model = await makeModel(
            fixture.store, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == key })
        await model.play(id: key)
        #expect(await eventually { player.timeline != nil })
        let timeline = try #require(player.timeline)
        #expect(timeline.isUsable)
        #expect(timeline.entries.allSatisfy { $0.anchor == .provenance })
        #expect(timeline.entries.last?.endMilliseconds == 600)
    }

    @Test func retryFromTheDetailLendsTheLoadedRecording() async throws {
        let fixture = try await TemporaryStore()
        defer { fixture.remove() }
        let key = DictationHistory.key(try await dictate(fixture.store, "violet harbor", minutesAgo: 5))
        let gated = GatedReads(fixture.store)
        let speech = ScriptedSpeech([.success("violent harbor")])
        let player = timingPlayer()
        let model = await makeModel(gated, speech: speech.transcriber, player: player, dwellClock: TestClock())
        #expect(await eventually { player.loadedID == key })
        #expect(gated.reads == 1)
        await model.retry(id: key, engine: SpeechEngineID.appleSpeech.rawValue)
        #expect(try await fixture.store.dictation(id: key)?.rawText == "violent harbor")
        #expect(gated.reads == 1)
        #expect(speech.state.withLock { $0.samples.map(\.count) } == [16_000])
        // The recording the player holds is untouched by the pass.
        #expect(player.audio?.isUnloaded == false)
    }
}
