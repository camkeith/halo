import AppKit
import Foundation
import HaloCore
import HaloData
import HaloUI
import Observation

/// The store calls the meeting page makes (add-meeting-capture D6, D16). `LocalStore` conforms; tests open a
/// temporary one.
nonisolated protocol MeetingPageStore: Sendable {
    func meeting(id: String) async throws -> MeetingRecord?
    func meetingPlaybackSnapshot(id: String) async throws -> MeetingPlaybackSnapshot?
    func renameMeeting(id: String, title: String?, at time: Date) async throws -> String?
    func renameOthersSpeaker(id: String, label: String?, at time: Date) async throws -> String?
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult
    func trashMeeting(id: String, at time: Date) async throws -> String
    func nameMeetingSpeakers(meetingID: String, names: [String: String?], at time: Date) async throws -> String?
    func removeMeetingMark(id: String) async throws
    func restoreMeetingMark(_ mark: MeetingMark) async throws -> Bool
}

extension LocalStore: MeetingPageStore {}

/// What every meeting page shares: the store, the coordinator and the app's routes.
@MainActor struct MeetingPageContext {
    var store: any MeetingPageStore
    /// The app's one coordinator; nil in a build without meetings (snapshots).
    var coordinator: MeetingCoordinator?
    /// What a language gets on this Mac now (D9).
    var languageSupport: @MainActor (DictationLanguage) -> MeetingLanguageSupport
    /// The echo remover's state (D10).
    var echoModel: @MainActor () -> MeetingEchoState
    var downloadEchoModel: @MainActor () -> Void
    /// Turn On on the my-side-only note: the Meeting audio row (D14).
    var openMeetingAudio: @MainActor () -> Void
    /// A title, a label or the Trash changed: the library lists refresh (D16).
    var onChanged: @MainActor () -> Void
    var playback: MeetingPlaybackController? = nil
    /// The speaker model's state and its download (add-meeting-speakers).
    var speakerModel: @MainActor () -> MeetingEchoState = { .notDownloaded }
    var downloadSpeakerModel: @MainActor () -> Void = {}
    /// Nil in a build or a snapshot without a language model service: the page is the transcript alone.
    var summaries: MeetingSummaries? = nil
    var now: @MainActor () -> Date = { Date() }
    var locale = Locale.current
    var timeZone = TimeZone.current
}

/// What summaries need beside the store (add-meeting-notes).
@MainActor struct MeetingSummaries {
    var summarizer: MeetingSummarizer
    var editor: MeetingSummaryEditor
    var machine: @MainActor () -> MeetingSummaryMapping.Machine
    var openModels: @MainActor () -> Void
    var window: @MainActor () -> NSWindow?
}

/// One meeting's page (D16): reads the meeting and its segments, refreshes once a second while it records or its
/// final pass runs, and routes the page's actions to the coordinator and the store. Renames and the In person switch
/// are journaled and go on the window's undo stack.
@MainActor @Observable final class MeetingPageModel {
    let id: String
    private(set) var input: MeetingViewInput?
    /// The meeting moved to Trash from this page; its host closes.
    private(set) var deleted = false
    private(set) var summaryRecord: MeetingSummaryRecord?
    /// The stored marks behind the page's mark rows, for Remove and its Undo (add-notch-meetings D14).
    @ObservationIgnored private var marks: [MeetingMark] = []
    /// The last Redact did not finish; the page says so once.
    var redactFailure: RedactFailure?
    private var tooShort = false

    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var onDeleted: (@MainActor (String) -> Void)?
    /// Called as the page builds a transcript row (the long-meeting test counts them).
    @ObservationIgnored var rowAppeared: (@MainActor @Sendable (String) -> Void)?
    @ObservationIgnored private let context: MeetingPageContext
    @ObservationIgnored private let playbackOwner = UUID()
    @ObservationIgnored private var mounted = false
    @ObservationIgnored private var readToken = UUID()
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var summaryObservation: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var keyObserver: (any NSObjectProtocol)?
    /// The language picked after the transcript was written, until Redo Final Transcript runs.
    @ObservationIgnored private var redoLanguage: DictationLanguage?
    /// What the chapters were last made from, and what they were (add-meeting-replay D6). `apply` runs on every
    /// snapshot, action and tick, so chapters are made again only when these change.
    @ObservationIgnored private var chapterInputs: ChapterInputs?
    @ObservationIgnored private var madeChapters: (chapters: [MeetingChapter], marks: [PlayerMark]) = ([], [])
    /// Whether the summary observation has given its first value, ended or never started. `summaryRecord` is nil
    /// until then on every open, so the first-words chapters wait for it (add-meeting-replay task 4.2).
    @ObservationIgnored private var summaryRead = false

    private struct ChapterInputs: Equatable {
        var summary: MeetingSummaryRecord?
        var durationMilliseconds: Int
        /// The shown lines of a finished meeting once its summary was read; nil otherwise.
        var turns: [MeetingChapters.Turn]?
    }

    init(id: String, context: MeetingPageContext) {
        self.id = id
        self.context = context
    }

    /// The speaker model's state is read here rather than kept from the last store read, so the Speakers sheet leaves
    /// "Downloading" when the download ends or fails: the readiness it reads is observable, and the view follows it.
    var state: MeetingViewState? {
        guard var input else { return nil }
        input.speakerModel = context.speakerModel()
        return MeetingViewState.make(input)
    }
    var playback: MeetingPlaybackController? { context.playback }

    /// The Summary tab; nil until the final transcript is written.
    var summary: MeetingSummaryViewState? {
        guard let input, input.phase == .done, let summaries = context.summaries else { return nil }
        return MeetingSummaryMapping.state(
            record: summaryRecord, activity: summaries.summarizer.activities[id],
            failure: summaries.summarizer.failures[id], tooShort: tooShort, machine: summaries.machine(),
            speakers: .init(speakers: input.speakers, callLabel: input.othersLabel, inPerson: input.inPerson),
            defaultTemplate: summaries.summarizer.defaultTemplate, timeZone: context.timeZone, locale: context.locale)
    }

    /// The page shows how much memory to free, so it reads again while the summary waits for some.
    var waitsForMemory: Bool { context.summaries?.summarizer.activities[id] == .waitingForMemory }

    /// Reads the page now and then once a second while the meeting records, waits for its final pass or can resume.
    func start() {
        if !mounted {
            mounted = true
            playback?.attach(id: id, owner: playbackOwner) { [weak self] in self?.clearSnapshot() }
            if let store = context.store as? LocalStore, playback != nil { observe(store) }
            if let store = context.store as? LocalStore, context.summaries != nil { observeSummary(store) }
            followKeyWindow()
        }
        startTicks()
    }

    private func startTicks() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                guard self.needsTicks else {
                    self.loop = nil
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        mounted = false
        readToken = UUID()
        observation?.cancel()
        observation = nil
        summaryObservation?.cancel()
        summaryObservation = nil
        // Read again on the next start, so a summary written meanwhile never shows first-words chapters first.
        summaryRead = false
        summaryRecord = nil
        loop?.cancel()
        loop = nil
        playback?.detach(owner: playbackOwner)
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        context.coordinator?.pageHidden(owner: playbackOwner)
    }

    /// While this page is on screen in the key window its summary needs no toast, and one that shows goes
    /// (add-notch-meetings D11).
    private func followKeyWindow() {
        guard let coordinator = context.coordinator, let window = context.summaries?.window else { return }
        let owner = playbackOwner
        coordinator.pageShown(id, owner: owner) { window()?.isKeyWindow == true }
        // AppKit posts this on the main thread.
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil
        ) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.pageMayBeKey(owner: owner) }
        }
    }

    private func observeSummary(_ store: LocalStore) {
        let id = id
        summaryObservation = Task { [weak self] in
            guard let updates = try? await store.observeMeetingSummary(id) else {
                self?.summaryRead = true
                self?.updateChapters()
                return
            }
            do {
                for try await record in updates {
                    guard !Task.isCancelled else { return }
                    self?.summaryRecord = record
                    self?.summaryRead = true
                    self?.updateChapters()
                }
            } catch {
                self?.summaryRecord = nil
                self?.summaryRead = true
                self?.updateChapters()
            }
        }
    }

    private func observe(_ store: LocalStore) {
        let token = readToken
        let id = id
        observation = Task { [weak self] in
            do {
                let updates = try await store.observeMeetingPlayback(id)
                // The observation can have buffered a pre-invalidation value. Read through the store's
                // exclusive gate so page publication waits for the mutation that stopped playback.
                for try await _ in updates {
                    guard let self, readToken == token, !Task.isCancelled else { return }
                    await refresh()
                }
            } catch {
                guard let self, readToken == token, !Task.isCancelled else { return }
                clearSnapshot()
                apply(nil)
            }
        }
    }

    private var needsTicks: Bool {
        guard let input, !deleted else { return false }
        switch input.phase {
        case .recording, .paused, .writing: return true
        case .done, .failed: return input.canResume
        }
    }

    func refresh() async {
        let token = readToken
        let current = UUID()
        request = current
        let snapshot = try? await context.store.meetingPlaybackSnapshot(id: id)
        guard readToken == token, request == current, !Task.isCancelled else { return }
        apply(snapshot)
    }

    private func clearSnapshot() {
        request = UUID()
        input = nil
    }

    private func apply(_ snapshot: MeetingPlaybackSnapshot?) {
        marks = snapshot?.marks ?? []
        input = snapshot.map { makeInput($0.record, segments: $0.segments, speakers: $0.speakers, marks: $0.marks) }
        tooShort = MeetingSummaryWriter.isTooShort(
            (snapshot?.segments ?? []).map {
                MeetingSummaryTurn(id: $0.id, track: $0.track, startMs: $0.startMs, endMs: $0.endMs, text: $0.text)
            })
        if let store = context.store as? LocalStore, mounted {
            playback?.present(
                snapshot?.record, segments: snapshot?.segments ?? [],
                shown: Set((input?.shownSegments ?? []).map(\.id)), owner: playbackOwner, store: store)
        }
        // After `present`: every path that clears the player leads to a new `apply`.
        updateChapters()
        if mounted, needsTicks { startTicks() }
    }

    /// Gives the player this meeting's chapters and ticks: the summary's topics, or else the first words said at each
    /// turn of a finished meeting. Nothing is stored, no model runs and nothing is logged.
    private func updateChapters() {
        guard mounted, let playback else { return }
        // Without summaries (or a store that has them) there is nothing to wait for.
        let read = summaryRead || context.summaries == nil || !(context.store is LocalStore)
        let inputs = ChapterInputs(
            summary: summaryRecord, durationMilliseconds: input?.durationMilliseconds ?? 0,
            turns: read && input?.phase == .done ? input.map(MeetingChapterMapping.turns) : nil)
        if inputs != chapterInputs {
            chapterInputs = inputs
            madeChapters = MeetingChapterMapping.make(
                inputs.summary, turns: inputs.turns, durationMilliseconds: inputs.durationMilliseconds)
        }
        playback.setChapters(madeChapters.chapters, marks: madeChapters.marks, owner: playbackOwner)
    }

    var actions: MeetingViewActions {
        MeetingViewActions(
            rename: { [weak self] title in self?.run { await $0.rename(title) } },
            setLanguage: { [weak self] raw in self?.run { await $0.setLanguage(raw) } },
            setInPerson: { [weak self] on in self?.run { await $0.setInPerson(on) } },
            pause: { [weak self] in self?.run { await $0.context.coordinator?.pause() } },
            resume: { [weak self] in self?.run { await $0.context.coordinator?.resume(meetingID: $0.id) } },
            stop: { [weak self] in self?.run { await $0.stopRecording() } },
            perform: { [weak self] action in self?.run { await $0.perform(action) } },
            renameCallAudio: { [weak self] label in self?.run { await $0.renameCallAudio(label) } },
            delete: { [weak self] in self?.run { await $0.delete() } },
            redact: { [weak self] segment in self?.run { await $0.redact(segment) } },
            summary: { [weak self] action in self?.run { await $0.perform(action) } },
            nameSpeakers: { [weak self] names in self?.run { await $0.nameSpeakers(names) } },
            tellSpeakersApart: { [weak self] in self?.run { await $0.tellSpeakersApart() } },
            downloadSpeakerModel: { [weak self] in self?.context.downloadSpeakerModel() },
            removeMark: { [weak self] id in self?.run { await $0.removeMark(id) } },
            rowAppeared: rowAppeared)
    }

    /// Runs an action and reads the page again after it.
    private func run(_ action: @escaping @MainActor (MeetingPageModel) async -> Void) {
        Task {
            await action(self)
            await self.refresh()
        }
    }

    // MARK: Actions

    func rename(_ title: String) async {
        await journal(actionName: "Rename Meeting") { store, now in
            try await store.renameMeeting(id: self.id, title: title, at: now)
        }
    }

    func renameCallAudio(_ label: String) async {
        let value = label.isEmpty ? nil : label
        await journal(actionName: "Rename Call Audio") { store, now in
            try await store.renameOthersSpeaker(id: self.id, label: value, at: now)
        }
    }

    /// The Speakers sheet's Save: one change set for every changed name, with Undo "Name Speakers".
    func nameSpeakers(_ names: [String: String?]) async {
        guard !names.isEmpty else { return }
        await journal(actionName: MeetingSpeakersSheetState.undoName) { store, now in
            try await store.nameMeetingSpeakers(meetingID: self.id, names: names, at: now)
        }
    }

    /// Remove on a mark's row. A mark is a time without words, so it is not journaled: Undo puts the same mark back
    /// (add-notch-meetings D14).
    func removeMark(_ id: String) async {
        if let mark = marks.first(where: { $0.id == id }) { await remove(mark) }
    }

    private func remove(_ mark: MeetingMark) async {
        let store = context.store
        do {
            try await store.removeMeetingMark(id: mark.id)
        } catch {
            HaloLog.app.notice("meeting journal failed reason=mark")
            return
        }
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                // Registered while undoing, so this one is the Redo.
                model.undoManager?.registerUndo(withTarget: model) { model in
                    MainActor.assumeIsolated { model.run { await $0.remove(mark) } }
                }
                model.undoManager?.setActionName(MeetingViewState.removeMark)
                model.run { _ in _ = try? await store.restoreMeetingMark(mark) }
            }
        }
        undoManager?.setActionName(MeetingViewState.removeMark)
    }

    /// Tell Speakers Apart for a meeting recorded before the model or with the switch off: the owner chose it, so
    /// its voices may be compared from now on, and the final transcript is written again with speakers. The choice is
    /// stored with the Redo in one write, so a Redo that is refused leaves the meeting as it was.
    func tellSpeakersApart() async {
        guard let coordinator = context.coordinator, input?.phase == .done else { return }
        redoLanguage = nil
        await coordinator.redoFinalTranscript(meetingID: id, comparesVoices: true)
    }

    func setInPerson(_ on: Bool) async {
        guard let coordinator = context.coordinator else { return }
        guard await coordinator.setInPerson(on, meetingID: id) != nil else { return }
        registerInPerson(previous: !on)
        context.onChanged()
    }

    func setLanguage(_ raw: String) async {
        guard let language = DictationLanguage(rawValue: raw), let coordinator = context.coordinator else { return }
        await coordinator.setLanguage(language, meetingID: id)
        switch input?.phase {
        case .done, .failed: redoLanguage = language
        default: redoLanguage = nil
        }
    }

    func stopRecording() async {
        guard let coordinator = context.coordinator, coordinator.currentMeetingID == id else { return }
        await coordinator.stop(reason: .owner)
    }

    func perform(_ action: MeetingNoteAction) async {
        switch action {
        case .turnOnMeetingAudio:
            context.openMeetingAudio()
        case .downloadEchoRemover:
            context.downloadEchoModel()
        case .redoFinalTranscript, .retry:
            redoLanguage = nil
            await context.coordinator?.redoFinalTranscript(meetingID: id)
        }
    }

    func perform(_ action: MeetingSummaryAction) async {
        guard let summaries = context.summaries else { return }
        switch action {
        case .summarize(let raw):
            let editor = summaries.editor
            summaries.summarizer.summarize(id, template: .init(rawValue: raw) ?? .general) { set in
                if let set { editor.registerUndo(set, name: "Summarize Again") }
            }
        case .cancel: summaries.summarizer.cancelForGood(id)
        case .openModels: summaries.openModels()
        case .play(let anchor): play(from: anchor)
        case .exportMarkdown: await export(.markdown, in: summaries.window())
        case .exportPDF: await export(.pdf, in: summaries.window())
        case .edit, .setOwner, .setDueDay, .setStatus, .remove, .add, .dismiss: await summaries.editor.apply(action)
        }
    }

    /// Plays both sides from the cited moment. Without audio, or while Halo captures, the page only shows the words.
    func play(from anchor: MeetingSummaryAnchor) {
        playback?.seek(to: Double(anchor.startMilliseconds) / 1_000)
        playback?.play()
    }

    private func export(_ format: MeetingExport.Format, in window: NSWindow?) async {
        guard let state else { return }
        await MeetingExport.save(format, meeting: state, summary: summary?.content, in: window)
    }

    enum RedactFailure {
        case nothingErased
        /// Nothing was erased: a new final transcript replaced the line.
        case transcriptChanged
        case inTrash
        /// The store committed the erasure, and an encrypted copy of the old audio is left.
        case cleanupLeft
        case unknown

        init(_ error: any Error) {
            self =
                switch error as? MeetingRedactionFailure {
                case .cleanupLeft: .cleanupLeft
                case .unknown: .unknown
                case .inTrash: .inTrash
                case nil: error as? StoreError == .conflict ? .transcriptChanged : .nothingErased
                }
        }

        var title: String {
            self == .cleanupLeft ? "The words are erased" : "Halo couldn\u{2019}t redact this."
        }
        var message: String {
            switch self {
            case .nothingErased: "Nothing was erased. Try again in a moment."
            case .transcriptChanged: "The transcript changed and nothing was erased. Find the words again."
            case .inTrash: "The meeting is in Trash and nothing was erased. Restore it first."
            case .cleanupLeft: "Halo finishes clearing the old audio the next time it opens."
            case .unknown: "Look at the transcript to see whether the words are still there."
            }
        }
    }

    /// Redact…: the words, the audio and everything written from this meeting are erased for good.
    func redact(_ segmentID: String) async {
        guard let store = context.store as? LocalStore else { return }
        context.summaries?.summarizer.cancel(id)
        do {
            try await store.redactMeetingSegment(meetingID: id, segmentID: segmentID)
        } catch {
            HaloLog.app.notice("meeting redact failed")
            redactFailure = RedactFailure(error)
        }
        context.onChanged()
    }

    /// Delete Meeting…: Trash with its audio kept for Restore (D6); the page's host closes.
    func delete() async {
        let changeSet: String
        do {
            changeSet = try await context.store.trashMeeting(id: id, at: context.now())
        } catch {
            HaloLog.app.notice("meeting journal failed reason=trash")
            return
        }
        // Only a meeting that reached Trash loses its pass; Restore queues it again.
        context.coordinator?.postPass.cancel(id)
        context.summaries?.summarizer.cancel(id)
        // Its stop or recovery toast goes too, so their buttons cannot act on a meeting in Trash (#116).
        context.coordinator?.meetingTrashed(id)
        deleted = true
        stop()
        context.onChanged()
        onDeleted?(changeSet)
    }

    func connectDeletion(to library: LibraryWindowModel) {
        let id = self.id
        onDeleted = { [weak library] changeSet in library?.meetingDeleted(id: id, changeSet: changeSet) }
    }

    // MARK: Undo

    /// Writes one journaled change and puts its undo on the window's stack: Undo reverts the change set, Redo writes
    /// the value again.
    private func journal(
        actionName: String, _ write: @escaping @MainActor (any MeetingPageStore, Date) async throws -> String?
    ) async {
        let store = context.store
        let change: String?
        do {
            change = try await write(store, context.now())
        } catch {
            HaloLog.app.notice("meeting journal failed reason=rename")
            return
        }
        guard let change else { return }
        context.onChanged()
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerRedo(actionName: actionName, write)
                model.run { model in
                    _ = try? await store.undoChangeSet(id: change, at: model.context.now())
                    model.context.onChanged()
                }
            }
        }
        undoManager.setActionName(actionName)
    }

    private func registerRedo(
        actionName: String, _ write: @escaping @MainActor (any MeetingPageStore, Date) async throws -> String?
    ) {
        undoManager?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.run { await $0.journal(actionName: actionName, write) }
            }
        }
        undoManager?.setActionName(actionName)
    }

    /// The In person switch goes back through the coordinator, so the call audio track follows it.
    private func registerInPerson(previous: Bool) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.run { await $0.setInPerson(previous) }
            }
        }
        undoManager.setActionName("Change In Person")
    }

    // MARK: Mapping

    private func makeInput(
        _ record: MeetingRecord, segments: [MeetingSegment], speakers: [MeetingSpeakerRecord], marks: [MeetingMark]
    ) -> MeetingViewInput {
        let coordinator = context.coordinator
        let language = record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
        let phase: MeetingPhase =
            switch record.state {
            case .recording: .recording
            case .paused: .paused
            case .processing, .interrupted: .writing
            case .done: .done
            case .failed: .failed(stoppedMilliseconds: record.finalStoppedMs ?? 0)
            }
        let live = coordinator?.currentMeetingID == id
        let duration = live ? coordinator?.elapsedMilliseconds ?? 0 : record.durationMs ?? 0
        let canResume = coordinator?.resumeDeadline(for: id).map { $0 > context.now() } ?? false
        let echo = coordinator?.postPass.echoNotRemoved.contains(id) == true ? context.echoModel() : nil
        return MeetingViewInput(
            id: id, title: record.title, startedAt: record.startedAt ?? record.createdAt, endedAt: record.endedAt,
            durationMilliseconds: duration, sourceApp: record.sourceApp, language: option(language),
            languages: DictationLanguage.allCases.map(option).sorted { $0.name < $1.name },
            languageSupport: context.languageSupport(language), redoLanguage: redoLanguage.map { option($0).name },
            phase: phase, inPerson: record.inPerson, othersCaptured: record.othersCaptured != .no,
            othersLabel: record.speakerOthers, speakers: speakers.map(Self.speaker),
            speakerModel: context.speakerModel(),
            separableAudio: record.recordings.contains {
                $0.track == (record.inPerson ? .me : .others) && $0.frameCount > 0
            },
            segments: segments.map { segment in
                MeetingSegmentInput(
                    id: segment.id, speaker: segment.track == .me ? .me : .others,
                    startMilliseconds: segment.startMs, endMilliseconds: segment.endMs, text: segment.text,
                    isFinal: segment.pass == .final, speakerID: segment.speakerID)
            },
            gaps: record.spans.compactMap(Self.gap),
            marks: marks.map { MeetingMarkInput(id: $0.id, milliseconds: $0.atMs) },
            finalEngine: record.finalEngine.flatMap(SpeechEngineID.init(rawValue:))?.displayName,
            finalMilliseconds: record.finalMs, echo: echo, audioKept: record.hasAudio,
            audioDeletedOn: record.state == .failed ? LocalStore.failedMeetingAudioDeletion(record) : nil,
            canResume: canResume, timeZone: context.timeZone)
    }

    nonisolated static func speaker(_ record: MeetingSpeakerRecord) -> MeetingSpeakerNames.Speaker {
        MeetingSpeakerNames.Speaker(
            id: record.id, track: record.track, ordinal: record.ordinal, name: record.name,
            personName: record.personName, isOwner: record.isOwner, mergedInto: record.mergedInto)
    }

    private func option(_ language: DictationLanguage) -> MeetingLanguageOption {
        MeetingLanguageOption(id: language.rawValue, name: Self.languageName(language, locale: context.locale))
    }

    static func languageName(_ language: DictationLanguage, locale: Locale) -> String {
        locale.localizedString(forLanguageCode: language.rawValue)?.capitalized ?? language.rawValue
    }

    /// The spans the transcript draws: pauses, dictations and lost call audio. Route and gate spans are not gaps, and
    /// a microphone rebuild is too short to read.
    static func gap(_ span: MeetingSpan) -> MeetingGapInput? {
        let reason: MeetingGapReason
        switch span.reason {
        case .paused: reason = .paused
        case .dictation: reason = .dictation
        case .rebuild, .stall, .othersUnavailable:
            guard span.track == .others else { return nil }
            reason = .callAudioLost
        case .speakers, .bleedGate: return nil
        }
        let speaker: MeetingSpeaker? = span.track.map { $0 == .me ? .me : .others }
        return MeetingGapInput(
            speaker: speaker, startMilliseconds: span.startMs, endMilliseconds: span.endMs, reason: reason)
    }

    /// What a language gets on this Mac from the speech service's status (D9); before the service answers, Ultra
    /// languages are taken as live and the rest as after the meeting.
    static func languageSupport(_ language: DictationLanguage, status: SpeechServiceStatus?) -> MeetingLanguageSupport {
        guard let status else { return language.isUltraLanguage ? .live : .afterMeeting }
        switch status.engine(for: language) {
        case .ultra?, .parakeetV2?: return .live
        case .appleSpeech?: return .afterMeeting
        case nil: return language.isUltraLanguage && status.engines[.ultra] == .loading ? .live : .none
        }
    }
}
