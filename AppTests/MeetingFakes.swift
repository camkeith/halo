import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Synchronization

@testable import Halo

/// A value behind a lock that `@Sendable` closures can read.
final class MeetingBox<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>

    init(_ value: Value) { mutex = Mutex(value) }

    var value: Value { mutex.withLock { $0 } }

    func set(_ value: Value) { mutex.withLock { $0 = value } }
}

/// A speech service for meetings (add-meeting-capture D22): live sessions answer each second from a script, repass
/// sessions return scripted final segments or a failure; every call is recorded.
final class FakeMeetingSpeech: MeetingSpeech {
    struct State {
        var requests: [UUID: SpeechSessionRequest] = [:]
        var begins: [SpeechSessionRequest] = []
        var updates: [UUID: Int] = [:]
        var audio: [UUID: Int] = [:]
        var references: [UUID: Int] = [:]
        var gates: [(track: MeetingTrack?, on: Bool)] = []
        var finished: [SpeechSessionRequest] = []
        var cancelled: [UUID] = []
        /// Languages with no engine: `beginSession` throws `noEngine`.
        var noEngine: Set<DictationLanguage> = []
        /// Tracks whose live session cannot open: `beginSession` throws.
        var noLive: Set<MeetingTrack> = []
        /// Speech flags for every live update; Me's when set.
        var speech: [Bool] = [false]
        var meSpeech: [Bool]?
        /// Confirmed segments by track and the session's update number (1 based), in session milliseconds.
        var live: [MeetingTrack: [Int: [LiveTranscriptSegment]]] = [:]
        /// Tentative words by track, sent with every live update.
        var volatile: [MeetingTrack: String] = [:]
        /// What each live update calls transcribed, by track; without an entry, every second sent so far.
        var transcribed: [MeetingTrack: Range<Int>] = [:]
        /// The last segments of a live session that finishes, by track.
        var liveTail: [MeetingTrack: [LiveTranscriptSegment]] = [:]
        /// Repass replies by track; a missing one returns one segment "final <track>".
        var repass: [MeetingTrack: Result<[LiveTranscriptSegment], MeetingPassFailure>] = [:]
    }

    let state = Mutex(State())
    private let repassGate = Mutex((held: false, waiting: [CheckedContinuation<Void, Never>]()))

    func script(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    /// Repass sessions wait at `beginSession` until `releaseRepass()`.
    func holdRepass() { repassGate.withLock { $0.held = true } }

    /// Repass sessions waiting at `beginSession`.
    var heldRepasses: Int { repassGate.withLock { $0.waiting.count } }

    func releaseRepass() {
        let waiting = repassGate.withLock { gate in
            gate.held = false
            defer { gate.waiting = [] }
            return gate.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    var snapshot: State { state.withLock { $0 } }

    func beginSession(_ request: SpeechSessionRequest) async throws -> SpeechEngineID {
        if request.kind == .meetingRepass {
            await withCheckedContinuation { continuation in
                let wait = repassGate.withLock { gate in
                    if gate.held { gate.waiting.append(continuation) }
                    return gate.held
                }
                if !wait { continuation.resume() }
            }
        }
        try state.withLock { state in
            if state.noEngine.contains(request.language) { throw SpeechServiceError.noEngine(request.language) }
            if request.kind == .meetingLive, let track = request.track, state.noLive.contains(track) {
                throw SpeechServiceError.sessionNotFound
            }
            state.requests[request.sessionID] = request
            state.begins.append(request)
        }
        return request.language.isUltraLanguage ? .ultra : .appleSpeech
    }

    func appendAudio(sessionID: UUID, samples: [Float]) async {
        state.withLock { $0.audio[sessionID, default: 0] += samples.count }
    }

    func appendAudioForUpdate(sessionID: UUID, samples: [Float]) async throws -> LiveTranscriptUpdate {
        try state.withLock { state in
            guard let request = state.requests[sessionID], let track = request.track else {
                throw SpeechServiceError.sessionNotFound
            }
            state.updates[sessionID, default: 0] += 1
            let number = state.updates[sessionID] ?? 0
            let flags = track == .me ? (state.meSpeech ?? state.speech) : state.speech
            return LiveTranscriptUpdate(
                confirmed: state.live[track]?[number] ?? [], volatile: state.volatile[track] ?? "", speech: flags,
                transcribed: state.transcribed[track] ?? 0..<number * 1_000)
        }
    }

    func appendMeetingReference(sessionID: UUID, samples: [Float]) async {
        state.withLock { $0.references[sessionID, default: 0] += samples.count }
    }

    func setMeetingGate(sessionID: UUID, on: Bool) async {
        state.withLock { $0.gates.append((track: $0.requests[sessionID]?.track, on: on)) }
    }

    func finishMeetingSession(sessionID: UUID, kind: SpeechSessionKind) async throws -> MeetingTranscript {
        let result: Result<[LiveTranscriptSegment], MeetingPassFailure> = state.withLock { state in
            guard let request = state.requests[sessionID] else { return .success([]) }
            state.finished.append(request)
            guard let track = request.track else { return .success([]) }
            guard kind == .meetingRepass else { return .success(state.liveTail[track] ?? []) }
            return state.repass[track]
                ?? .success([LiveTranscriptSegment(startMilliseconds: 0, endMilliseconds: 900, text: "final \(track)")])
        }
        switch result {
        case .success(let segments):
            return MeetingTranscript(
                segments: segments, engine: .ultra, audioMilliseconds: 0, decodeMilliseconds: 1_400)
        case .failure(let failure):
            throw failure
        }
    }

    func cancelSession(sessionID: UUID) async {
        state.withLock { $0.cancelled.append(sessionID) }
    }

    /// The service restarted: every open live session is gone, so its next update throws `sessionNotFound`.
    func dropLiveSessions() {
        state.withLock { state in
            state.requests = state.requests.filter { $0.value.kind != .meetingLive }
        }
    }

    /// Live sessions opened for `track`, in order.
    func liveBegins(_ track: MeetingTrack) -> [SpeechSessionRequest] {
        snapshot.begins.filter { $0.kind == .meetingLive && $0.track == track }
    }
}

/// A Me source the test can feed with timed chunks. With `fails` it cannot start, as with no
/// input device or microphone access turned off.
final class NullMic: MeetingMicSource {
    private let continuation = Mutex<AsyncStream<TimedChunk>.Continuation?>(nil)
    private let starts = Mutex(0)
    private let failing: Mutex<Bool>

    init(fails: Bool = false) { failing = Mutex(fails) }

    /// Later starts throw (or start again).
    func setFails(_ fails: Bool) { failing.withLock { $0 = fails } }

    func startInput() throws {
        if failing.withLock({ $0 }) { throw CocoaError(.featureUnsupported) }
        starts.withLock { $0 += 1 }
    }

    func stopInput() {
        continuation.withLock { continuation in
            continuation?.finish()
            continuation = nil
        }
    }

    func timedChunks() -> AsyncStream<TimedChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: TimedChunk.self)
        self.continuation.withLock { $0 = continuation }
        return stream
    }

    func yield(_ chunk: TimedChunk) { continuation.withLock { _ = $0?.yield(chunk) } }

    var startCount: Int { starts.withLock { $0 } }
}

/// A system audio source that never touches Core Audio; the test yields chunks and posts events.
final class FakeSystemAudio: SystemAudioSource {
    private struct State {
        var sender: SystemAudioRecording.Sender?
        var starts = 0
        var stops = 0
    }
    private let state = Mutex(State())

    deinit { state.withLock { $0.sender?.finish() } }

    func start() throws -> SystemAudioRecording {
        state.withLock { state in
            if let sender = state.sender { return sender.recording }
            let sender = SystemAudioRecording.Sender()
            state.sender = sender
            state.starts += 1
            return sender.recording
        }
    }

    func stop() {
        state.withLock {
            $0.stops += 1
            $0.sender?.finish()
            $0.sender = nil
        }
    }

    func yield(_ chunk: TimedChunk) { state.withLock { _ = $0.sender?.chunks.yield(chunk) } }
    func post(_ event: SystemAudioEvent) { state.withLock { _ = $0.sender?.events.yield(event) } }

    var starts: Int { state.withLock { $0.starts } }
    var stops: Int { state.withLock { $0.stops } }
}

/// Records each power assertion call in order.
final class FakePowerAssertion: PowerAssertion {
    private let log = Mutex<[String]>([])

    func create() { log.withLock { $0.append("create") } }
    func release() { log.withLock { $0.append("release") } }

    var calls: [String] { log.withLock { $0 } }
}

/// A sleep notifier the test drives; it records when the acknowledgement came.
final class FakeSleepNotifier: SleepNotifier {
    private struct Handlers {
        var willSleep: @Sendable (@escaping @Sendable () -> Void) -> Void
        var didWake: @Sendable () -> Void
    }

    private let handlers = Mutex<Handlers?>(nil)
    private let acknowledged = Mutex(0)

    func start(
        willSleep: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
        didWake: @escaping @Sendable () -> Void
    ) {
        handlers.withLock { $0 = Handlers(willSleep: willSleep, didWake: didWake) }
    }

    func stop() { handlers.withLock { $0 = nil } }

    /// Sends will-sleep; `onAcknowledge` runs when the coordinator acknowledges.
    func sleep(onAcknowledge: @escaping @Sendable () -> Void = {}) {
        handlers.withLock { $0 }?.willSleep { [self] in
            onAcknowledge()
            acknowledged.withLock { $0 += 1 }
        }
    }

    func wake() { handlers.withLock { $0 }?.didWake() }

    var acknowledgements: Int { acknowledged.withLock { $0 } }
}

/// A probe runner with a fixed answer that counts its runs.
final class FixedProbe: TapProbeRunner {
    private let runs = Mutex(0)
    let nonZero: Bool

    init(nonZero: Bool) { self.nonZero = nonZero }

    func run() async throws -> TapProbeReading {
        runs.withLock { $0 += 1 }
        return TapProbeReading(samples: nonZero ? [0, 0.3] : [0, 0])
    }

    var count: Int { runs.withLock { $0 } }
}

/// A temporary store whose `finishMeetingJournal` can be held, to cut off a save as a sleep would.
final class GatedMeetingStore: MeetingStore {
    private struct Gate {
        var held = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var arrived = 0
    }

    let base: LocalStore
    private let gate = Mutex(Gate())
    private let journalsFail = Mutex(false)
    private let resumeFails = Mutex(false)
    private let sleepStopWriteFails = Mutex(false)
    private let recoveryFailures = Mutex<Int?>(nil)
    @MainActor var onCreate: (@MainActor @Sendable () -> Void)?

    init(_ base: LocalStore) { self.base = base }

    /// Every later `beginMeetingJournal` throws, as a full or failing store would.
    func failJournals() { journalsFail.withLock { $0 = true } }

    func failResume() { resumeFails.withLock { $0 = true } }

    func failSleepStopWrite() { sleepStopWriteFails.withLock { $0 = true } }

    func failRecovery() { recoveryFailures.withLock { $0 = 0 } }

    var failedRecoveries: Int { recoveryFailures.withLock { $0 ?? 0 } }

    func holdFinishes() { gate.withLock { $0.held = true } }

    func releaseFinishes() {
        let waiting = gate.withLock { gate in
            gate.held = false
            defer { gate.waiting = [] }
            return gate.waiting
        }
        for waiter in waiting { waiter.resume() }
    }

    /// Finishes that reached the gate while it was held.
    var heldFinishes: Int { gate.withLock { $0.arrived } }

    var lastMeetingRecoveryBatch: MeetingRecoveryBatch? { get async { await base.lastMeetingRecoveryBatch } }

    func meetingCalendarPermit() async throws -> MeetingCalendarPermit? {
        try await base.meetingCalendarPermit()
    }

    func createMeeting(
        createdAt: Date, title: String?, sourceApp: String?, inPerson: Bool, language: String?,
        calendarSeriesKey: String?, occurrenceDate: Date?, calendarProof: MeetingCalendarProof?, comparesVoices: Bool
    ) async throws -> String {
        onCreate?()
        return try await base.createMeeting(
            createdAt: createdAt, title: title, sourceApp: sourceApp, inPerson: inPerson, language: language,
            calendarSeriesKey: calendarSeriesKey, occurrenceDate: occurrenceDate, calendarProof: calendarProof,
            comparesVoices: comparesVoices)
    }

    func beginMeetingJournal(
        id: String, track: MeetingTrack, startOffsetMs: Int, createdAt: Date, audioExpiresAt: Date?
    ) async throws {
        if journalsFail.withLock({ $0 }) { throw CocoaError(.fileWriteUnknown) }
        try await base.beginMeetingJournal(
            id: id, track: track, startOffsetMs: startOffsetMs, createdAt: createdAt, audioExpiresAt: audioExpiresAt)
    }

    func appendMeetingAudio(id: String, track: MeetingTrack, samples: [Float]) async throws {
        try await base.appendMeetingAudio(id: id, track: track, samples: samples)
    }

    func finishMeetingJournal(id: String, track: MeetingTrack) async throws {
        await withCheckedContinuation { continuation in
            let wait = gate.withLock { gate in
                guard gate.held else { return false }
                gate.arrived += 1
                gate.waiting.append(continuation)
                return true
            }
            if !wait { continuation.resume() }
        }
        try await base.finishMeetingJournal(id: id, track: track)
    }

    func insertLiveSegments(
        meetingID: String, track: MeetingTrack, segments: [MeetingSegmentDraft], onSpeakers: Bool,
        redactionGeneration: Int
    ) async throws {
        try await base.insertLiveSegments(
            meetingID: meetingID, track: track, segments: segments, onSpeakers: onSpeakers,
            redactionGeneration: redactionGeneration)
    }

    func addSpan(meetingID: String, _ span: MeetingSpan) async throws {
        try await base.addSpan(meetingID: meetingID, span)
    }

    func addMeetingMark(meetingID: String, atMs: Int, at time: Date) async throws -> MeetingMark? {
        try await base.addMeetingMark(meetingID: meetingID, atMs: atMs, at: time)
    }

    func removeMeetingMark(id: String) async throws { try await base.removeMeetingMark(id: id) }

    func resumeMeeting(id: String, gapStartMs: Int, gapEndMs: Int) async throws -> Int {
        if resumeFails.withLock({ $0 }) { throw CocoaError(.fileWriteUnknown) }
        return try await base.resumeMeeting(id: id, gapStartMs: gapStartMs, gapEndMs: gapEndMs)
    }

    func setMeetingState(
        id: String, _ state: MeetingState, endedAt: Date?, durationMs: Int?, autoStopReason: String?
    ) async throws {
        if state == .processing, autoStopReason == MeetingStopReason.sleep.rawValue,
            sleepStopWriteFails.withLock({ $0 })
        {
            throw CocoaError(.fileWriteUnknown)
        }
        try await base.setMeetingState(
            id: id, state, endedAt: endedAt, durationMs: durationMs, autoStopReason: autoStopReason)
    }

    func setMeetingLanguage(id: String, language: String?) async throws {
        try await base.setMeetingLanguage(id: id, language: language)
    }

    func prepareFinalTranscript(id: String, language: String?, comparesVoices: Bool) async throws {
        try await base.prepareFinalTranscript(id: id, language: language, comparesVoices: comparesVoices)
    }

    func setOthersCaptured(id: String, _ value: OthersCaptured) async throws {
        try await base.setOthersCaptured(id: id, value)
    }

    func markFinalFailed(id: String, stoppedMs: Int, redactionGeneration: Int) async throws {
        try await base.markFinalFailed(id: id, stoppedMs: stoppedMs, redactionGeneration: redactionGeneration)
    }

    func commitFinalTranscript(
        id: String, tracks: [MeetingTrack: MeetingTranscript], redactionGeneration: Int
    ) async throws {
        try await base.commitFinalTranscript(id: id, tracks: tracks, redactionGeneration: redactionGeneration)
    }

    func setInPerson(id: String, _ inPerson: Bool, at time: Date) async throws -> String? {
        try await base.setInPerson(id: id, inPerson, at: time)
    }

    func linkMeetingCalendar(id: String, title: String, seriesKey: String?, occurrenceDate: Date) async throws {
        try await base.linkMeetingCalendar(id: id, title: title, seriesKey: seriesKey, occurrenceDate: occurrenceDate)
    }

    func trashMeeting(id: String, at time: Date) async throws -> String {
        try await base.trashMeeting(id: id, at: time)
    }

    func deleteMeetingNow(id: String) async throws {
        try await base.deleteMeetingNow(id: id)
    }

    func recoverMeeting(id: String) async throws -> Bool {
        let shouldFail = recoveryFailures.withLock { count in
            guard let previous = count else { return false }
            count = previous + 1
            return true
        }
        if shouldFail { throw CocoaError(.fileWriteUnknown) }
        return try await base.recoverMeeting(id: id)
    }

    func meeting(id: String) async throws -> MeetingRecord? {
        try await base.meeting(id: id)
    }

    func meetingIDs(in states: [MeetingState]) async throws -> [String] {
        try await base.meetingIDs(in: states)
    }

    func readFrames(recordingID: String, first: Int, count: Int) async throws -> [Float] {
        try await base.readFrames(recordingID: recordingID, first: first, count: count)
    }
}

/// One coordinator over fakes for every seam and a temporary store (add-meeting-capture D22).
@MainActor final class MeetingRig {
    static let timebase = MachTimebase(numer: 125, denom: 3)
    /// Host ticks per second under the 125/3 timebase.
    static let ticksPerSecond: UInt64 = 24_000_000

    let temporary: TemporaryStore
    let store: any MeetingStore
    let gated: GatedMeetingStore?
    let speech = FakeMeetingSpeech()
    let clock = TestClock()
    let date = MeetingBox(Date(timeIntervalSince1970: 1_800_000_000))
    let host = MeetingBox<UInt64>(1_000_000_000)
    let settings: MeetingSettings
    let power = FakePowerAssertion()
    let sleep = FakeSleepNotifier()
    let probe: FixedProbe
    let calendar: CalendarLinkTests.FakeCalendar
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("halo-meeting-tests-\(UUID().uuidString)"))
    var free: Int64? = 50_000_000_000
    var route = OutputRoute.headphones
    var hide = CaptureHideState.shown
    var language = DictationLanguage.en
    /// Microphones made from now on cannot start.
    var micFails = false
    private(set) var systems: [FakeSystemAudio] = []
    private(set) var systemAudioScopes: [SystemAudioTap.Scope] = []
    private(set) var mics: [NullMic] = []
    /// Every notice the coordinator showed, each as a toast (#116, add-notch-meetings D10).
    private(set) var notices: [MeetingNotice] = []
    /// Every toast posted, oldest first, and the keys retired.
    private(set) var toasts: [NoticeCenter.FeatureToast] = []
    private(set) var retired: [String] = []
    /// The live toast per key (an index into `toasts`), as the notice center keeps them: a newer one replaces it,
    /// a retire or a claimed action removes it.
    private(set) var liveToasts: [String: Int] = [:]
    private(set) var announcements: [(text: String, priority: MeetingAnnouncer.Priority)] = []
    private(set) var opened: [String] = []
    /// Meetings a toast's Delete moved to Trash, with their change sets.
    private(set) var trashed: [(id: String, changeSet: String)] = []
    private(set) var firstUses = 0
    var termsAccepted = true
    /// The speaker model's readiness; off by default.
    var speakerModelReady = false
    private(set) var termsAsked = 0
    private(set) var coordinator: MeetingCoordinator!

    init(
        consentShown: Bool = true, probe granted: TapProbeVerdict? = .granted, probeNonZero: Bool = false,
        calendar: CalendarLinkTests.FakeCalendar = CalendarLinkTests.FakeCalendar(access: false),
        gateFinishes: Bool = false
    ) async throws {
        temporary = try await TemporaryStore()
        if gateFinishes {
            let gated = GatedMeetingStore(temporary.store)
            self.gated = gated
            store = gated
        } else {
            gated = nil
            store = temporary.store
        }
        let name = "halo-meeting-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        settings = MeetingSettings(defaults: defaults)
        settings.consentShown = consentShown
        settings.lastProbe = granted
        probe = FixedProbe(nonZero: probeNonZero)
        self.calendar = calendar
        let date = date
        let host = host
        coordinator = MeetingCoordinator(
            MeetingCoordinator.Dependencies(
                store: store, speech: speech,
                makeMic: { [unowned self] in
                    let mic = NullMic(fails: micFails)
                    mics.append(mic)
                    return mic
                },
                makeSystemAudio: { [unowned self] scope in
                    systemAudioScopes.append(scope)
                    let system = FakeSystemAudio()
                    systems.append(system)
                    return system
                },
                probe: probe, calendar: CalendarLink(source: calendar, now: { date.value }), settings: settings,
                language: { [unowned self] in language }, power: power, sleep: sleep,
                freeBytes: { [unowned self] in free }, route: { [unowned self] in route },
                hideState: { [unowned self] in hide }, presentingChord: { nil },
                pasteboard: PasteboardWriter(pasteboard: pasteboard, sourceBundleID: "io.github.camkeith.halo.dev"),
                announcer: MeetingAnnouncer { [unowned self] text, priority in
                    announcements.append((text, priority))
                },
                clock: clock, now: { date.value }, hostNow: { host.value }, timebase: Self.timebase,
                termsAccepted: { [unowned self] in termsAccepted },
                speakerModelReady: { [unowned self] in speakerModelReady }))
        coordinator.onToast = { [unowned self] notice, toast in
            if let notice { notices.append(notice) }
            toasts.append(toast)
            liveToasts[toast.key] = toasts.count - 1
            return true
        }
        coordinator.onRetireToast = { [unowned self] key in
            retired.append(key)
            liveToasts[key] = nil
        }
        coordinator.onOpenMeeting = { [unowned self] id in opened.append(id) }
        coordinator.onTrashedMeeting = { [unowned self] id, changeSet in trashed.append((id, changeSet)) }
        coordinator.onTermsNeeded = { [unowned self] in termsAsked += 1 }
        coordinator.onFirstUse = { [unowned self] in firstUses += 1 }
        coordinator.activate()
    }

    /// Chooses `action` on the live toast under `key`, as the notice center does: the action is claimed before it
    /// runs, a refusal leaves the toast, and the work it started is awaited. False when nothing ran.
    @discardableResult
    func choose(_ action: MeetingNoticeAction, on key: String = MeetingToasts.stopKey) async -> Bool {
        guard let index = liveToasts[key] else { return false }
        return await choose(action, onToastAt: index)
    }

    /// Chooses `action` on toast `index` even when it is no longer live: a stale button a test kept.
    @discardableResult
    func choose(_ action: MeetingNoticeAction, onToastAt index: Int) async -> Bool {
        let toast = toasts[index]
        guard
            let button = [toast.primary, toast.secondary].compactMap({ $0 }).first(where: {
                $0.title == action.rawValue
            })
        else { return false }
        let wasLive = liveToasts[toast.key] == index
        if wasLive { liveToasts[toast.key] = nil }
        let before = coordinator.toastWork
        guard button.perform() else {
            if wasLive, liveToasts[toast.key] == nil { liveToasts[toast.key] = index }
            return false
        }
        if let work = coordinator.toastWork, work != before { await work.value }
        return true
    }

    func remove() {
        pasteboard.releaseGlobally()
        temporary.remove()
    }

    /// Moves time one second per tick and waits for the coordinator's tick; `dateStep` jumps the wall clock.
    func tick(_ count: Int = 1, dateStep: TimeInterval = 1) async {
        for _ in 0..<count {
            guard coordinator.currentMeetingID != nil else { return }
            let before = coordinator.ticks
            _ = await eventually { self.clock.sleepers > 0 }
            date.set(date.value.addingTimeInterval(dateStep))
            host.set(host.value + Self.ticksPerSecond)
            clock.advance(by: .seconds(1))
            _ = await eventually { self.coordinator.ticks > before }
        }
    }

    func advanceDate(_ seconds: TimeInterval) {
        date.set(date.value.addingTimeInterval(seconds))
    }

    /// A Zoom call with input (and output when `output`) at pid 900, offered as a candidate.
    static func zoom(output: Bool = true) -> CallActivity {
        let process = AudioProcess(
            objectID: 900, pid: 900, bundleID: "us.zoom.xos", runsInput: true, runsOutput: output)
        return CallActivity(
            input: [process], inputAndOutput: output ? [process] : [], headphones: false,
            candidates: [CallCandidate(pid: 900, appID: "us.zoom.xos", name: "Zoom", byCalendar: false)])
    }

    func meeting(_ id: String) async throws -> MeetingRecord? {
        try await temporary.store.meeting(id: id)
    }

    /// Polls an async condition every 5 ms for up to 5 s.
    func until(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + waitLimit(.seconds(5))
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    /// Waits until the meeting's state is `state`.
    func state(_ id: String, is state: MeetingState) async -> Bool {
        await until { (try? await meeting(id))?.state == state }
    }
}
