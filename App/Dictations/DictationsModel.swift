import AppKit
import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Observation

typealias DictationDeleteCommit = @MainActor @Sendable (Set<String>) -> Void

/// The store operations the Dictations section uses. `LocalStore` conforms; tests pass a temporary one.
protocol DictationsStore: Sendable {
    func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary]
    func dictationSummary(id: String) async throws -> DictationSummary?
    func dictation(id: String) async throws -> DictationRecord?
    func historyPublication(id: String) async -> (@Sendable () async throws -> Bool)?
    func readSamples(recordingID: String) async throws -> [Float]
    /// The recording decrypted into one zeroable buffer (add-transcript-player D9).
    func readSampleBuffer(recordingID: String) async throws -> DecryptedSamples
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool
    func retryDictation(id: String, fields: DictationTextFields) async throws
    func restorePreviousTranscript(id: String) async throws -> Bool
    func setAIEditUndone(id: String, _ undone: Bool) async throws
    func setCorrectedText(id: String, text: String?) async throws
    func undoReplacement(dictationID: String, ordinal: Int, at time: Date) async throws -> String?
    func replacementMark(dictationID: String) async throws -> LocalStore.ReplacementMark?
    func restoreReplacements(_ mark: LocalStore.ReplacementMark) async throws -> String?
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String>
    func trashDictations(ids: [String], at time: Date) async throws -> DictationTrashResult?
    func trashAllDictations(at time: Date) async throws -> DictationTrashResult?
    func undoChangeSet(id: String, at time: Date) async throws -> UndoResult
    /// The short titles Halo wrote (add-notes-ai D17).
    func writtenTitles(kind: ItemTitleKind, ids: [String]) async throws -> [String: String]
    func titleSource(kind: ItemTitleKind, id: String) async throws -> String?
    func removeItemTitle(kind: ItemTitleKind, id: String) async throws -> String?
    func restoreItemTitle(_ title: String, for kind: ItemTitleKind, id: String, source: String) async throws -> Bool
}

/// What Settings › Privacy › Delete All Dictations, Move to Trash did (add-trash-everywhere D8).
enum DictationsTrashOutcome: Equatable {
    /// The change set and how many moved; Undo reverts the set.
    case moved(DictationTrashResult)
    /// There was no dictation to move.
    case nothing
    case failed
}

extension LocalStore: DictationsStore {}

extension DictationsStore {
    /// Stores without titles (test fakes) show none.
    func writtenTitles(kind: ItemTitleKind, ids: [String]) async throws -> [String: String] { [:] }
    func titleSource(kind: ItemTitleKind, id: String) async throws -> String? { nil }
    func removeItemTitle(kind: ItemTitleKind, id: String) async throws -> String? { nil }
    func restoreItemTitle(_ title: String, for kind: ItemTitleKind, id: String, source: String) async throws -> Bool {
        false
    }

    func historyPublication(id: String) async -> (@Sendable () async throws -> Bool)? { nil }

    /// Stores without a zeroable reader (test fakes) copy the samples once.
    func readSampleBuffer(recordingID: String) async throws -> DecryptedSamples {
        DecryptedSamples(copying: try await readSamples(recordingID: recordingID))
    }
}

/// The live Dictations section (add-dictation-history D7 to D10, D14): loads every stored summary (in pages of 200,
/// so the whole list is in memory) and the selected record, and maps them to
/// `DictationsViewState`. A change to one dictation re-reads that row only; a full reload runs on attach, Delete All
/// and retention sweeps. It performs the section's actions against the store, the player, the retry engine and the
/// pasteboard. Fineness is measured off the main actor. Nothing here logs text.
@MainActor @Observable final class DictationsModel {
    /// What the model reads from the rest of the app. Tests pass fixed values.
    struct Environment {
        /// The active chord's spoken name, or nil when VoiceOver uses the selected chord.
        var chord: @MainActor (Bool) -> String? = { _ in "Fn" }
        /// The controller's last transcript session, for Paste Last Transcript (D7).
        var lastTranscriptID: @MainActor () -> UUID? = { nil }
        /// Settings › General › Write short titles (add-notes-ai D19).
        var writesTitles: @MainActor () -> Bool = { false }
        var replaceLastTranscript: @MainActor (UUID, String) -> Void = { _, _ in }
        var dictationsDeleted: @MainActor (Set<String>) -> Void = { _ in }
        /// The last transcript's AI edit was undone (true) or redone, so the notch's More menu offers the other
        /// (improve-notch-island D13).
        var lastAIEditChanged: @MainActor (UUID, Bool) -> Void = { _, _ in }
        var lastCorrectionChanged: @MainActor (UUID, Bool) -> Void = { _, _ in }
        var openPrivacySettings: @MainActor () -> Void = {}
        var openDictationSettings: @MainActor () -> Void = {}
        /// The library's Try Again: opens the store that failed to open (QA RES-1).
        var tryAgain: @MainActor () -> Void = {}
        /// The library failed to open and its disk is nearly full (QA RES-3).
        var libraryOutOfSpace: @MainActor () -> Bool = { false }
        /// True while a dictation is capturing, so replay never starts into the microphone (D8).
        var isCapturing: @MainActor () -> Bool = { false }
        var clock: @MainActor () -> DictationsClock = { .current() }
        var postLibraryOutcome: @MainActor (NoticeCatalog.LibraryOutcome) -> Void = { _ in }
        var copyClock: any Clock<Duration> = ContinuousClock()
        /// Times the word timing pass's dwell (add-transcript-player D6).
        var dwellClock: any Clock<Duration> = ContinuousClock()
        /// Speaks a copy or a transcription starting and ending to VoiceOver.
        var announce: @MainActor (String) -> Void = DictationsModel.postAnnouncement
        /// Shelf Copy buttons follow this set. The model owns the two-second timer (issue #92).
        var onCopiedIDs: @MainActor (Set<String>) -> Void = { _ in }
        /// The dictionary and snippets as dictation last copied them, for Retry and first transcription, and the
        /// common-word answers for a set of words (add-personalization D5, D23). Empty until the library opens.
        var glossary: @MainActor () -> AppGlossary = { .empty }
        var snippets: @MainActor () -> SnippetSet = { .empty }
        var commonWords: @MainActor (Set<String>, DictationLanguage) -> CommonWords = { _, _ in CommonWords() }
        /// Settings › Dictation › Learn from my corrections (D11).
        var learnFromCorrections: @MainActor () -> Bool = { true }
        /// The dictionary's store, for learning, Add to Dictionary and the rebuild after a replacement's Undo writes
        /// a tombstone; nil until the library opens.
        var personalization: @MainActor () -> PersonalizationStore? = { nil }
        /// A dictation moved to Trash from this section: the main window registers Undo and shows its notice
        /// (add-trash-everywhere D7).
        var movedToTrash: @MainActor (DictationTrashResult, _ id: String) -> Void = { _, _ in }
    }

    /// What the last Correct… taught Halo, shown under that dictation's text until the selection changes (D11).
    struct Learned {
        let dictationID: String
        let changeSetID: String
        let pairs: [LearnedPair]
    }

    static let pageSize = 200

    private(set) var summaries: [DictationSummary] = []
    private(set) var selection: String?
    private(set) var record: DictationRecord?
    /// The latest successful Copy, retained for callers that show a single confirmation.
    private(set) var copiedID: String?
    private(set) var copiedIDs: Set<String> = []
    /// Retries and transcriptions running or failed, by dictation id.
    private(set) var transcriptions: [String: DictationTranscription] = [:]
    /// Dictations launch recovery is transcribing now (D4).
    private(set) var recovering: Set<String> = []
    /// The learned line under the text (add-personalization D11).
    private(set) var learned: Learned?
    /// The dictation whose Correct… sheet a menu asked for, until the detail opens it (add-personalization D11).
    private(set) var pendingCorrect: String?
    /// A Retry of a corrected dictation waiting for "Retry replaces your corrected text." (D23): its id and engine.
    private(set) var pendingRetry: (id: String, engine: String)?
    /// Names on screen added from a popover in this run, so their Add to Dictionary goes away at once.
    private var addedTerms: Set<String> = []
    /// False until the first load ends; the store being nil after `attach` means the library is locked.
    private var loaded = false
    /// The first load could not read the list: the section shows why, with Try Again, never a skeleton that stays.
    private var loadFailed = false
    private var rowFineness: [String: DictationFineness] = [:]
    private var detailFineness: DictationFineness?
    /// Retry engines by "language|engine", refreshed with each load.
    private var retryOptions: [String: [SpeechEngineID]] = [:]

    /// The window's undo manager, for "Undo Retry" (D9). Set by the host.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var store: (any DictationsStore)?
    @ObservationIgnored private var storeAttachment = UUID()
    @ObservationIgnored private var attached = false
    @ObservationIgnored private let retry: DictationRetry
    @ObservationIgnored let player: TranscriptPlayer
    @ObservationIgnored private var timings = WordTimingCache()
    /// The dictation whose detail the open main window shows. Only its recording, and one that is playing, are held
    /// decrypted (add-transcript-player D9).
    @ObservationIgnored private var shownDetail: String?
    /// The audio read that is running, which Play joins; replaced, with a new number, by the next one.
    @ObservationIgnored private var audioLoad: (id: String, number: Int, task: Task<Void, Never>)?
    @ObservationIgnored private var audioLoads = 0
    /// The shown detail's dwell and word timing pass.
    @ObservationIgnored private var playerTask: Task<Void, Never>?
    /// The shown dictation whose audio could not be read: the detail says so instead of loading forever (D7).
    private var failedAudioID: String?
    @ObservationIgnored private let history: DictationHistory?
    @ObservationIgnored private let pasteboard: any PasteboardWriting
    @ObservationIgnored private let settings: DictationHistorySettings
    @ObservationIgnored private let environment: Environment
    /// Cleans a retry's words (add-dictation-cleanup D11); nil keeps them as transcribed.
    @ObservationIgnored private let cleanup: DictationRetryCleanup?
    @ObservationIgnored private var changes: Task<Void, Never>?
    /// Memory pressure drops the cached word times (add-transcript-player D5).
    @ObservationIgnored private var pressure: (any DispatchSourceMemoryPressure)?
    @ObservationIgnored private var copiedTasks: [String: Task<Void, Never>] = [:]
    /// Bumped by each load, so an older load that ends late does not overwrite a newer one.
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var reloadsInFlight = 0

    init(
        retry: DictationRetry, player: TranscriptPlayer, history: DictationHistory?, pasteboard: any PasteboardWriting,
        settings: DictationHistorySettings, environment: Environment = Environment(),
        cleanup: DictationRetryCleanup? = nil
    ) {
        self.retry = retry
        self.player = player
        self.history = history
        self.pasteboard = pasteboard
        self.settings = settings
        self.environment = environment
        self.cleanup = cleanup
        player.stopped = { [weak self] in self?.releaseUnlessShown() }
    }

    isolated deinit {
        changes?.cancel()
        pressure?.cancel()
        audioLoad?.task.cancel()
        playerTask?.cancel()
        for task in copiedTasks.values { task.cancel() }
    }

    // MARK: Store and changes

    /// The open library, or nil when it could not be opened (the locked state, R3). Loads the first pages.
    func attach(_ store: (any DictationsStore)?) async {
        self.store = store
        storeAttachment = UUID()
        attached = true
        await reload()
    }

    /// Follows the history's change stream until the model goes away.
    func start() {
        guard changes == nil, let history else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.releaseWordTimes() }
        }
        source.activate()
        pressure = source
        changes = Task { [weak self] in
            for await change in await history.changes() {
                guard let self else { return }
                switch change {
                case .changed(let id):
                    self.recovering.remove(id)
                    await self.refresh(id: id)
                case .removed(let id): await self.refresh(id: id)
                case .deletedAll, .reloaded: await self.reload()
                case .transcribing(let id): self.recovering.insert(id)
                case .recoveredNotice, .notSaved: break
                }
            }
        }
    }

    /// Loads every summary page, the selected record and the retry options again.
    func reload() async {
        loadGeneration += 1
        let generation = loadGeneration
        reloadsInFlight += 1
        defer { reloadsInFlight -= 1 }
        guard let store else {
            summaries = []
            record = nil
            // The library locked: the recording unloads and its samples are zeroed, and word times go (D9).
            unloadPlayer()
            timings.removeAll()
            loaded = attached
            return
        }
        var all: [DictationSummary] = []
        do {
            var cursor: DictationSummary?
            while true {
                let page = try await store.dictationSummaries(before: cursor, limit: Self.pageSize)
                all += page
                guard page.count == Self.pageSize, let last = page.last else { break }
                cursor = last
            }
        } catch {
            HaloLog.app.notice("history list failed reason=\(DictationHistory.reason(error), privacy: .public)")
            // A list already shown stays; a first load that fails says so instead of loading forever (QA F12).
            if generation == loadGeneration, !loaded || loadFailed {
                loadFailed = true
                loaded = true
            }
            return
        }
        // A row's text changes only through a `changed` refresh, which measures it again; known rows keep theirs.
        var fineness: [String: DictationFineness] = [:]
        for summary in all where summary.cleanedDiffers && !summary.aiEditUndone && summary.state == .done {
            if let known = rowFineness[summary.id] {
                fineness[summary.id] = known
            } else {
                fineness[summary.id] = await self.fineness(of: summary.id, store: store)
            }
        }
        var options: [String: [SpeechEngineID]] = [:]
        for summary in all where summary.state == .done && summary.hasAudio {
            let key = Self.optionsKey(language: summary.language, engine: summary.engine)
            if options[key] == nil {
                options[key] = await engineOptions(language: summary.language, engine: summary.engine)
            }
        }
        let titles = (try? await store.writtenTitles(kind: .dictation, ids: all.map(\.id))) ?? [:]
        for index in all.indices { all[index].writtenTitle = titles[all[index].id] }
        guard generation == loadGeneration else { return }
        summaries = all
        // A retention sweep may have removed audio: its word times go with it (add-transcript-player D6).
        timings.keep(Set(all.lazy.filter(\.hasAudio).map(\.id)))
        rowFineness = fineness
        retryOptions = options
        loaded = true
        loadFailed = false
        // The detail column is never blank while rows exist: the newest is selected when nothing (or a deleted
        // row) was.
        if selection.map({ id in !all.contains { $0.id == id } }) ?? true { selection = all.first?.id }
        // A dictation moved to Trash or erased from anywhere stops playing (add-trash-everywhere D3).
        if let loaded = player.loadedID, !all.contains(where: { $0.id == loaded }) { unloadPlayer() }
        await loadRecord()
    }

    /// Re-reads one dictation's row after it changed, appeared or went away, then the selection and the detail.
    func refresh(id: String) async {
        guard let store else { return }
        // A full reload already reading the list would put back the row as it was: read the list again instead.
        guard reloadsInFlight == 0 else {
            await reload()
            return
        }
        let generation = loadGeneration
        var summary: DictationSummary?
        do {
            summary = try await store.dictationSummary(id: id)
        } catch {
            HaloLog.app.notice("history list failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        var fineness: DictationFineness?
        if let summary, summary.cleanedDiffers, !summary.aiEditUndone, summary.state == .done {
            fineness = await self.fineness(of: id, store: store)
        }
        if let summary, summary.state == .done, summary.hasAudio {
            await refreshRetryOptions(language: summary.language, engine: summary.engine)
        }
        summary?.writtenTitle = await writtenTitle(of: id, store: store)
        guard generation == loadGeneration, reloadsInFlight == 0 else {
            await reload()
            return
        }
        summaries.removeAll { $0.id == id }
        rowFineness[id] = fineness
        if let summary {
            let index =
                summaries.firstIndex { ($0.createdAt, $0.id) < (summary.createdAt, summary.id) } ?? summaries.endIndex
            summaries.insert(summary, at: index)
        }
        if selection.map({ id in !summaries.contains { $0.id == id } }) ?? true { selection = summaries.first?.id }
        await loadRecord()
    }

    private func writtenTitle(of id: String, store: any DictationsStore) async -> String? {
        (try? await store.writtenTitles(kind: .dictation, ids: [id]))?[id]
    }

    private func fineness(of id: String, store: any DictationsStore) async -> DictationFineness? {
        guard let full = try? await store.dictation(id: id) else { return nil }
        return await Self.measure(raw: full.rawText, shown: full.shownText)
    }

    private func engineOptions(language: String?, engine: String?) async -> [SpeechEngineID] {
        await retry.retryOptions(language: Self.language(language), current: engine.flatMap(SpeechEngineID.init))
    }

    /// Fills the retry engines for one language and engine when they are missing, and reads every known set again
    /// while a speech model is still loading, so an engine that finishes loading after the list loaded is offered at
    /// the next selection or change (QA F3).
    private func refreshRetryOptions(language: String?, engine: String?) async {
        let key = Self.optionsKey(language: language, engine: engine)
        let stale = await retry.engineMayArrive()
        guard retryOptions[key] == nil || stale else { return }
        retryOptions[key] = await engineOptions(language: language, engine: engine)
        guard stale else { return }
        var read: Set<String> = [key]
        for summary in summaries where summary.state == .done && summary.hasAudio {
            let other = Self.optionsKey(language: summary.language, engine: summary.engine)
            guard read.insert(other).inserted else { continue }
            retryOptions[other] = await engineOptions(language: summary.language, engine: summary.engine)
        }
    }

    /// A retry or a transcription of `id` is running here or in launch recovery.
    private func isRunning(_ id: String) -> Bool {
        transcriptions[id] == .running || recovering.contains(id)
    }

    // MARK: State

    /// What the library window draws from this model (add-library-views): each row's fineness and whether fineness
    /// shows, so Home words a dictation as this list does, and the creation instants of the rows this list shows
    /// (nil before the first load), so the toolbar counts them.
    var libraryInputs: (fineness: [String: DictationFineness], showFineness: Bool, rowDates: [Date]?) {
        let rowDates: [Date]? = !loaded || loadFailed ? nil : store == nil ? [] : summaries.map(\.createdAt)
        return (rowFineness, settings.showFineness, rowDates)
    }

    /// The section, ready to draw.
    var state: DictationsViewState {
        state(voiceOverRunning: NSWorkspace.shared.isVoiceOverEnabled)
    }

    func state(voiceOverRunning: Bool) -> DictationsViewState {
        let clock = environment.clock()
        let availability: DictationsAvailability =
            if !loaded {
                .loading
            } else if store == nil {
                environment.libraryOutOfSpace() ? .libraryOutOfSpace : .libraryLocked
            } else if loadFailed {
                .unavailable
            } else if settings.keep == .off {
                .historyOff
            } else {
                .ready
            }
        let rows = summaries.map(rowInput)
        return DictationsViewState.build(
            rows: rows, selection: selection, detail: record.map(detailInput), availability: availability,
            chord: environment.chord(voiceOverRunning),
            keepWindow: settings.keep.seconds == nil ? nil : settings.keep.title,
            showFineness: settings.showFineness, clock: clock, copiedID: copiedID, copiedIDs: copiedIDs)
    }

    /// The actions the views send, each running its async work in a task.
    var actions: DictationsActions {
        var actions = DictationsActions(
            select: { [weak self] id in Task { await self?.select(id: id) } },
            play: { [weak self] id in Task { await self?.play(id: id) } },
            pause: { [weak self] in self?.player.pause() },
            retry: { [weak self] id, engine in Task { await self?.retry(id: id, engine: engine) } },
            transcribe: { [weak self] id in Task { await self?.transcribe(id: id) } },
            copy: { [weak self] id in Task { await self?.copy(id: id) } },
            delete: { [weak self] id in Task { await self?.delete(id: id) } },
            toggleAIEdit: { [weak self] id in Task { await self?.toggleAIEdit(id: id) } },
            restorePrevious: { [weak self] id in Task { await self?.restorePrevious(id: id) } },
            openPrivacySettings: { [weak self] in self?.environment.openPrivacySettings() },
            openDictationSettings: { [weak self] in self?.environment.openDictationSettings() },
            tryAgain: { [weak self] in self?.tryAgain() },
            undoReplacement: { [weak self] id, ordinal in
                Task { await self?.undoReplacement(id: id, ordinal: ordinal) }
            },
            undoAllReplacements: { [weak self] id in Task { await self?.undoAllReplacements(id: id) } },
            addToDictionary: { [weak self] _, term in Task { await self?.addToDictionary(term: term) } },
            correct: { [weak self] id, text in Task { await self?.correct(id: id, text: text) } },
            undoLearned: { [weak self] in Task { await self?.undoLearned() } },
            confirmRetry: { [weak self] retry in Task { await self?.confirmRetry(retry) } },
            requestCorrect: { [weak self] id in self?.requestCorrect(id: id) },
            correctOpened: { [weak self] in self?.pendingCorrect = nil })
        actions.player = playerActions
        actions.playbackSource = { [weak self] in self?.player }
        actions.removeWrittenTitle = { [weak self] id in Task { await self?.removeWrittenTitle(id: id) } }
        return actions
    }

    /// The player row's actions (add-transcript-player D11, D12).
    private var playerActions: TranscriptPlayerActions {
        TranscriptPlayerActions(
            play: { [weak self] in
                guard let self, let id = self.selection else { return }
                Task { await self.play(id: id) }
            },
            pause: { [weak self] in self?.player.pause() },
            seek: { [weak self] in self?.player.seek(to: $0) },
            setSpeedNotch: { [weak self] in self?.player.setSpeed(PlaybackSpeed(notch: $0)) },
            scrubbing: { [weak self] in self?.player.scrubbing($0) },
            engage: { [weak self] in self?.startTiming() },
            playFromText: { [weak self] location, play in
                self?.startTiming()
                guard let self, let start = self.player.wordStart(at: location) else { return }
                if play, self.environment.isCapturing() { return }
                self.player.seekToWord(at: start, play: play)
            })
    }

    private func rowInput(_ summary: DictationSummary) -> DictationRowInput {
        let done = summary.state == .done
        return DictationRowInput(
            id: summary.id, createdAt: summary.createdAt, preview: done ? summary.preview : "",
            appName: summary.appName, audioMilliseconds: summary.audioMilliseconds,
            status: done ? .done : .untranscribed, outcome: summary.outcome.map(Self.outcome),
            recovered: summary.recovered, fineness: rowFineness[summary.id], canPlay: summary.hasAudio,
            retryEngines: done && summary.hasAudio ? engines(language: summary.language, engine: summary.engine) : [],
            // A corrected dictation shows its corrected text: Undo AI Edit has nothing to change there (D23).
            aiEditUndone: summary.cleanedDiffers && !summary.corrected ? summary.aiEditUndone : nil,
            transcribing: isRunning(summary.id), fieldGroupID: summary.fieldGroupID,
            writtenTitle: done ? summary.writtenTitle : nil)
    }

    private func detailInput(_ record: DictationRecord) -> DictationDetailInput {
        let done = record.state == .done
        let engine = record.engine.flatMap(SpeechEngineID.init)
        let playing = player.loadedID == record.id
        return DictationDetailInput(
            id: record.id, createdAt: record.createdAt, rawText: DictationShownText.nonblank(record.rawText) ?? "",
            cleanedText: DictationShownText.nonblank(record.cleanedText),
            aiEditUndone: record.aiEditUndone, status: done ? .done : .untranscribed,
            outcome: record.outcome.map(Self.outcome), recovered: record.recovered, appName: record.appName,
            audioMilliseconds: record.audioMilliseconds, language: languageName(record.language),
            engine: engine?.displayName ?? record.engine, decodeMilliseconds: record.decodeMilliseconds,
            fineness: detailFineness, cleanupRan: record.cleanupModel != nil,
            previousEngine: record.previousText == nil
                ? nil : record.previousEngine.map { SpeechEngineID(rawValue: $0)?.displayName ?? $0 },
            audio: audio(record),
            retryEngines: done && record.hasAudio ? engines(language: record.language, engine: record.engine) : [],
            isLastTranscript: environment.lastTranscriptID().map(DictationHistory.key) == record.id,
            isPlaying: playing && player.isPlaying, playbackPosition: playing ? player.position : 0,
            transcription: recovering.contains(record.id) ? .running : transcriptions[record.id] ?? .idle,
            copied: copiedIDs.contains(record.id),
            correctedText: record.correctedText.map { DictationShownText.nonblank($0) ?? "" },
            replacements: record.replacements.map(replacementInput),
            learned: learned.flatMap { $0.dictationID == record.id ? $0.pairs : nil }?
                .map { DictationLearnedPair(wrong: $0.wrong, right: $0.right) } ?? [],
            confirmingRetry: pendingRetry?.id == record.id, opensCorrect: pendingCorrect == record.id,
            player: playerState(record), writtenTitle: record.writtenTitle)
    }

    /// The player row for a record with readable audio (add-transcript-player D7, D11).
    private func playerState(_ record: DictationRecord) -> TranscriptPlayerState? {
        guard record.hasAudio, !record.audioUnreadable, record.recordingID != nil, failedAudioID != record.id else {
            return nil
        }
        let locale = environment.clock().locale
        let labels = PlaybackSpeed.allCases.map { $0.label(locale: locale) }
        let values = PlaybackSpeed.allCases.map { $0.accessibilityValue(locale: locale) }
        guard player.loadedID == record.id else {
            let seconds = Double(record.audioMilliseconds ?? 0) / 1000
            return TranscriptPlayerState(
                id: record.id, availability: .loading, duration: seconds, speedNotch: player.speed.notch,
                speedLabels: labels, speedValues: values)
        }
        return TranscriptPlayerState(
            id: record.id, availability: .ready, duration: player.duration, isPlaying: player.isPlaying,
            isEngaged: player.isEngaged, speedNotch: player.speed.notch, speedLabels: labels, speedValues: values,
            version: player.version, timed: player.timeline?.isUsable ?? false, armedFromWord: player.armedFromWord,
            seeks: player.seeks)
    }

    private func replacementInput(_ item: StoredReplacement) -> DictationReplacementInput {
        let key = TermFold.key(item.replacement)
        let known = addedTerms.contains(key) || environment.glossary().glossary.entries.contains { $0.key == key }
        return DictationReplacementInput(
            ordinal: item.ordinal, original: item.original, replacement: item.replacement,
            occurrence: item.occurrence, kind: Self.kind(item.kind), source: Self.source(item.source),
            clipboardMissing: item.note == .clipboardMissing, undone: item.undone,
            canAddToDictionary: item.source == .screen && item.kind != .snippet && !known)
    }

    private func engines(language: String?, engine: String?) -> [DictationEngineOption] {
        (retryOptions[Self.optionsKey(language: language, engine: engine)] ?? []).map {
            DictationEngineOption(id: $0.rawValue, name: $0.displayName)
        }
    }

    private func audio(_ record: DictationRecord) -> DictationAudio {
        if record.audioUnreadable || failedAudioID == record.id { return .unreadable }
        if record.hasAudio { return .available }
        guard record.state == .done else { return .unreadable }
        // The window that deleted the audio is not kept, and the setting may have changed since.
        return .deleted
    }

    private func languageName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return environment.clock().locale.localizedString(forLanguageCode: raw)?.capitalized ?? raw
    }

    // MARK: Actions

    /// The empty state's Try Again: a library that is not open is opened again by the app (QA RES-1); an open
    /// library whose list could not be read reads it again here (QA F12).
    func tryAgain() {
        guard store != nil else { return environment.tryAgain() }
        Task { await reload() }
    }

    func select(id: String?) async {
        guard id != selection else { return }
        // The learned line belongs to the dictation it was shown with (D11).
        learned = nil
        // A new detail unloads the old recording, which zeroes its samples (add-transcript-player D9).
        if player.loadedID != id { unloadPlayer() }
        selection = id
        await loadRecord()
    }

    /// Plays `id`. Reading and decrypting the audio can wait behind other store work, so the play is dropped when the
    /// detail changed meanwhile or a dictation is capturing.
    func play(id: String) async {
        guard !environment.isCapturing() else { return }
        if player.loadedID != id {
            if selection != id { await select(id: id) }
            await loadAudio(id: id)
        }
        if player.loadedID == id, !environment.isCapturing() {
            startTiming()
            player.play()
        }
        // A dictation began while the audio was read, or the output failed: a row's recording is not kept.
        releaseUnlessShown()
    }

    /// True when `id` is a listed dictation whose audio can be read (the Controls menu, add-transcript-player D13).
    func canPlay(id: String) -> Bool {
        guard failedAudioID != id, summaries.first(where: { $0.id == id })?.hasAudio == true else { return false }
        return record?.id != id || record?.audioUnreadable == false
    }

    /// Controls › Skip Back and Skip Forward.
    func skipPlayback(by seconds: Double) {
        startTiming()
        player.skip(by: seconds)
    }

    /// The window closed (D8): the recording unloads and its samples are zeroed. Nothing is read again until
    /// `detailShown`.
    func stopPlayback() {
        shownDetail = nil
        unloadPlayer()
        timings.removeAll()
    }

    /// The open window shows the detail of `id`, or none (Back, another section, the window closed). The shown detail's
    /// recording is read and decrypted; one that left the screen is zeroed, unless it plays on (add-transcript-player
    /// D9).
    func detailShown(_ id: String?) {
        guard id != shownDetail else { return }
        let left = shownDetail
        shownDetail = id
        if left != nil {
            if player.isPlaying { holdTiming() } else { unloadPlayer() }
        }
        // Opening a dictation again tries a recording that could not be read again.
        if id != nil { failedAudioID = nil }
        // When the selection still has to follow, its own load prepares the player.
        if let id, let record, record.id == id { preparePlayer(record) }
    }

    /// Playback stopped outside a shown detail (a row played in the list, or Back while playing): the recording is
    /// zeroed at once. Its position is remembered, and Play reads it again.
    private func releaseUnlessShown() {
        guard let loaded = player.loadedID, loaded != shownDetail, !player.isPlaying else { return }
        unloadPlayer()
    }

    /// A dictation is about to capture (the history sink's `willCapture`): playback pauses and keeps its position,
    /// and a running word timing pass is cancelled, to run again once the dictation settles (add-transcript-player
    /// D6, D8).
    func captureWillStart() {
        player.pause()
        guard runningTiming != nil else { return }
        holdTiming()
        timingWaitsForSettle = true
    }

    /// Cancels the dwell or the running pass and keeps it to ask for again.
    private func holdTiming() {
        playerTask?.cancel()
        playerTask = nil
        pendingTiming = runningTiming ?? pendingTiming
        runningTiming = nil
    }

    /// The dictation settled: a timing pass that a capture held back runs now, if its detail is still shown.
    func captureDidSettle() {
        guard timingWaitsForSettle else { return }
        timingWaitsForSettle = false
        startTiming()
    }

    private func unloadPlayer() {
        audioLoad?.task.cancel()
        audioLoad = nil
        playerTask?.cancel()
        playerTask = nil
        pendingTiming = nil
        runningTiming = nil
        timingWaitsForSettle = false
        failedAudioID = nil
        alignment = nil
        player.unload()
    }

    /// Reads the record's audio into the player when its detail is shown, then its envelope off the main actor, then,
    /// after a 300 ms dwell, its word times (add-transcript-player D5, D9). A selected row, or any record while the
    /// window is closed, reads nothing. A text change realigns the cached words at once.
    private func preparePlayer(_ record: DictationRecord?) {
        guard let record, record.hasAudio, !record.audioUnreadable, record.recordingID != nil else {
            if player.loadedID != nil || audioLoad != nil { unloadPlayer() }
            // Retention removed the audio: its word times go too.
            if let record, !record.hasAudio { timings.remove(record.id) }
            return
        }
        if player.loadedID == record.id {
            align(record)
            awaitDwell()
            return
        }
        // Audio that could not be read is read again when the dictation is opened again or Play is asked for.
        guard shownDetail == record.id, failedAudioID != record.id else { return }
        startLoad(id: record.id)
    }

    /// Reads the audio of `id` into the player, joining the read that is already running, so a recording is never
    /// decrypted twice at once.
    private func loadAudio(id: String) async {
        guard player.loadedID != id else { return }
        startLoad(id: id)
        await audioLoad?.task.value
    }

    private func startLoad(id: String) {
        guard audioLoad?.id != id else { return }
        audioLoad?.task.cancel()
        audioLoads += 1
        let number = audioLoads
        audioLoad = (
            id, number,
            Task { [weak self] in
                await self?.readAudio(id: id, number: number)
                if self?.audioLoad?.number == number { self?.audioLoad = nil }
            }
        )
    }

    private func readAudio(id: String, number: Int) async {
        guard let store else { return }
        let found: DictationRecord
        let samples: DecryptedSamples
        do {
            guard let record = try await store.dictation(id: id), let recordingID = record.recordingID, record.hasAudio,
                !record.audioUnreadable, selection == id, !Task.isCancelled
            else { return }
            found = record
            samples = try await store.readSampleBuffer(recordingID: recordingID)
        } catch {
            HaloLog.app.error("history playback failed reason=\(DictationHistory.reason(error), privacy: .public)")
            if selection == id, audioLoad?.number == number { failedAudioID = id }
            return
        }
        let audio = DecryptedAudio(samples: samples)
        guard selection == id, audioLoad?.number == number else {
            audio.unload()
            return
        }
        failedAudioID = nil
        player.load(id: id, kind: .dictation, audio: audio)
        // In the same main-actor turn as the load, so Play while the envelope is computed starts the pass at once.
        if !timings.contains(id) {
            pendingTiming = PendingTiming(id: id, audio: audio, language: Self.language(found.language))
            awaitDwell()
        }
        align(found)
        Task { [weak self] in
            let envelope = await Task.detached(priority: .userInitiated) { audio.envelope() }.value
            // Opened again meanwhile, the recording has a new owner, and this one was zeroed while it was measured.
            guard let self, self.player.audio === audio else { return }
            self.player.setEnvelope(envelope, for: id)
        }
    }

    /// Starts the waiting pass once its detail has been shown for the dwell.
    private func awaitDwell() {
        guard let pending = pendingTiming, pending.id == shownDetail, playerTask == nil else { return }
        playerTask = Task { [weak self, clock = environment.dwellClock] in
            try? await clock.sleep(for: Self.timingDwell)
            guard !Task.isCancelled else { return }
            self?.startTiming()
        }
    }

    /// The word timing pass waits this long on a shown detail, so moving on at once starts none (D6).
    static let timingDwell = Duration.milliseconds(300)

    private struct PendingTiming {
        var id: String
        var audio: DecryptedAudio
        var language: DictationLanguage
    }

    /// The pass waiting for its dwell; Play, a contour hover or a word click start it at once.
    @ObservationIgnored private var pendingTiming: PendingTiming?
    /// The pass running now, so a capture can cancel it and ask again after it settles.
    @ObservationIgnored private var runningTiming: PendingTiming?
    /// A capture held the pending pass back; `captureDidSettle` starts it.
    @ObservationIgnored private(set) var timingWaitsForSettle = false
    /// Bumped by each pass, so a cancelled pass that ends late does not clear a newer one.
    @ObservationIgnored private var timingGeneration = 0
    /// Timing passes started, for tests (add-transcript-player D6).
    @ObservationIgnored private(set) var timingPassesStarted = 0

    /// Starts the waiting timing pass now. Never while capturing: it waits for the dictation to settle. A row played in
    /// the list has no text to light, so its pass waits for its detail.
    func startTiming() {
        guard let pending = pendingTiming, pending.id == shownDetail, player.loadedID == pending.id else { return }
        guard !environment.isCapturing() else {
            timingWaitsForSettle = true
            return
        }
        pendingTiming = nil
        runningTiming = pending
        timingGeneration += 1
        timingPassesStarted += 1
        let generation = timingGeneration
        playerTask?.cancel()
        playerTask = Task { [weak self, retry] in
            let words = await retry.wordTimes(audio: pending.audio, language: pending.language)
            guard let self else { return }
            if self.timingGeneration == generation { self.runningTiming = nil }
            guard !Task.isCancelled, let words else { return }
            self.timings.set(words, for: pending.id)
            if let record = self.record, record.id == pending.id { self.align(record) }
        }
    }

    /// Whether the word times of `id` are cached, for tests.
    func hasWordTimes(id: String) -> Bool { timings.contains(id) }

    /// Memory pressure: the cached word times go, except the shown dictation's, which a text change realigns.
    func releaseWordTimes() { timings.keep(Set([player.loadedID].compactMap(\.self))) }

    /// What the player's timeline was aligned to, so a record read again unchanged is not aligned again.
    private struct Alignment: Equatable {
        var id: String
        var text: String
        var replacements: [StoredReplacement]
    }

    @ObservationIgnored private var alignment: Alignment?
    /// Alignments run, for tests.
    @ObservationIgnored private(set) var alignments = 0

    /// Aligns the cached words to the shown text off the main actor (a Retry, Correct… or Undo AI Edit changes it).
    /// Live replacement and snippet ranges count as anchored by provenance (D5), so a trigger-only dictation still
    /// follows.
    private func align(_ record: DictationRecord) {
        guard player.loadedID == record.id else { return }
        let next = Alignment(
            id: record.id, text: record.shownText, replacements: record.replacements.filter { !$0.undone })
        guard next != alignment else { return }
        guard let words = timings.words(for: record.id) else {
            // No words yet, or they were dropped: a timeline of another text must not light this one.
            alignment = nil
            player.setTimeline(nil, for: record.id)
            return
        }
        alignment = next
        alignments += 1
        let language = Self.language(record.language)
        Task { [weak self] in
            let timeline = await Task.detached(priority: .userInitiated) {
                let provenance = next.replacements.compactMap { item in
                    DictationsViewState.occurrence(item.occurrence, of: item.replacement, in: next.text).map {
                        NSRange($0, in: next.text)
                    }
                }
                return WordTimeline(
                    shownText: next.text, words: words, language: language, provenanceRanges: provenance)
            }.value
            // The text changed or the recording was unloaded meanwhile: a newer alignment, or none, applies.
            guard let self, self.alignment == next else { return }
            self.player.setTimeline(timeline, for: next.id)
        }
    }

    /// Transcribes the stored audio with `engine` and keeps the replaced transcript for Restore (D9). A corrected
    /// dictation first asks "Retry replaces your corrected text." in its detail (add-personalization D23).
    func retry(id: String, engine: String) async {
        guard let chosen = SpeechEngineID(rawValue: engine), let store, !isRunning(id) else { return }
        if (try? await store.dictation(id: id))?.correctedText != nil {
            await select(id: id)
            pendingRetry = (id, engine)
            return
        }
        await runTranscription(id: id, engine: chosen)
    }

    /// The answer to "Retry replaces your corrected text.": Retry runs it, Cancel changes nothing.
    func confirmRetry(_ retry: Bool) async {
        guard let pending = pendingRetry else { return }
        pendingRetry = nil
        guard retry, let chosen = SpeechEngineID(rawValue: pending.engine) else { return }
        await runTranscription(id: pending.id, engine: chosen)
    }

    /// The first transcription of an untranscribed dictation, with the engine dictation would use.
    func transcribe(id: String) async {
        await runTranscription(id: id, engine: nil)
    }

    /// The notice's in-place Retry (improve-notch-island D10, D16): the same history pass with dictation's engine,
    /// silent here because `NoticeCenter` announces its result. The stored dictation on success, nil on failure.
    func retryInPlace(id: String) async -> DictationRecord? {
        guard let store, !isRunning(id) else { return nil }
        let attachment = storeAttachment
        // The notice can authenticate pending audio before it is visible in the library.
        if let publish = await store.historyPublication(id: id), (try? await publish()) != true {
            return nil
        }
        guard attachment == storeAttachment,
            let fields = await runTranscription(id: id, engine: nil, announces: false),
            attachment == storeAttachment, transcriptions[id] == nil,
            let record = try? await store.dictation(id: id), attachment == storeAttachment,
            transcriptions[id] == nil, record.state == .done, !record.aiEditUndone, record.correctedText == nil,
            record.rawText == fields.rawText, record.cleanedText == (fields.cleanedText ?? fields.rawText),
            record.engine == fields.engine, record.language == fields.language,
            record.decodeMilliseconds == fields.decodeMilliseconds, record.cleanupModel == fields.cleanupModel,
            record.cleanupMilliseconds == fields.cleanupMilliseconds,
            !record.shownText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return record
    }

    func copy(id: String) async {
        let text: String?
        if let record, record.id == id {
            text = record.shownText
        } else {
            text = try? await store?.dictation(id: id)?.shownText
        }
        guard let text, !text.isEmpty else { return }
        writeCopy(text, id: id)
    }

    /// Shelf eligibility depends on the stored outcome, not on the cached detail or the drawn preview.
    func copyFromShelf(id: String, isEligible: @MainActor () -> Bool) async {
        guard isEligible(), let record = try? await store?.dictation(id: id),
            record.state == .done, NotchShelf.showsPreview(RecentDictationsCache.outcome(record.outcome)),
            !record.shownText.isEmpty, isEligible()
        else { return }
        writeCopy(record.shownText, id: id)
    }

    private func writeCopy(_ text: String, id: String) {
        guard pasteboard.copyPlain(text) else { return }
        copiedTasks[id]?.cancel()
        copiedID = id
        copiedIDs.insert(id)
        environment.announce(DictationsCopy.copied)
        environment.onCopiedIDs(copiedIDs)
        copiedTasks[id] = Task { [weak self, clock = environment.copyClock] in
            try? await clock.sleep(for: DictationsCopy.confirmationDuration)
            guard !Task.isCancelled, let self else { return }
            self.copiedIDs.remove(id)
            self.copiedTasks[id] = nil
            if self.copiedID == id { self.copiedID = nil }
            self.environment.onCopiedIDs(self.copiedIDs)
        }
    }

    /// Move to Trash (add-trash-everywhere D2): no question; the main window shows the Undo notice. The text and the
    /// encrypted audio stay in Trash until Put Back, Delete Now, Empty Trash or the purge.
    @discardableResult func delete(id: String) async -> DictationDeletion? {
        guard let store, !isRunning(id) else { return nil }
        do {
            guard let result = try await store.trashDictations(ids: [id], at: Date()) else { return nil }
            evictDeleted([id])
            environment.movedToTrash(result, id)
            await history?.post(.removed(id: id))
            await reload()
            return .finished
        } catch {
            HaloLog.app.notice("history delete failed reason=\(DictationHistory.reason(error), privacy: .public)")
            environment.postLibraryOutcome(.dictationDeleteRefused(session: UUID(uuidString: id)))
            return .failed
        }
    }

    /// Delete Immediately uses the committed identifiers even if file cleanup fails.
    @discardableResult func erase(id: String) async -> DictationDeletion? {
        guard let store, !isRunning(id) else { return nil }
        let result = await performDeletion { try await store.deleteDictation(id: id, onCommit: $0) }
        switch result {
        case .failed: environment.postLibraryOutcome(.dictationDeleteRefused(session: UUID(uuidString: id)))
        case .cleanupIncomplete: environment.postLibraryOutcome(.dictationCleanupIncomplete)
        case .finished: break
        }
        return result
    }

    /// Delete on an Ask message that Halo refused to remember (add-agent-memory D4): the message goes with the dictations
    /// that spoke it, and every copy of them here.
    func eraseRefusedMessage(_ versionID: String, in store: LocalStore) async -> DictationDeletion {
        await performDeletion { commit in
            _ = try await store.eraseRefusedMessage(versionID: versionID) { commit?(Set($0.dictationIDs)) }
        }
    }

    /// Forget on a memory (add-agent-memory D6), with every copy here of the dictations that spoke it. When they are kept,
    /// only the copies in RAM go. False while the disk is not clean yet; throws when nothing was forgotten.
    func forgetMemory(
        _ question: MemoryForgetQuestion, chosen: Set<MemoryForgetState.Choice>, in store: LocalStore,
        onCommit: @escaping @MainActor (MemoryForgetReport) -> Void
    ) async throws -> Bool {
        guard chosen.contains(.dictations) else {
            let isClean = try await store.forgetMemory(question, choices: chosen) { report in
                self.evictDeleted(Set(report.dictationIDs))
                onCommit(report)
            }
            // A replaced transcript can be gone too, with its Restore.
            if !question.dictationIDs.isEmpty || question.alsoIn.contains(where: { $0.kind == .dictation }) {
                await everythingChanged()
            }
            return isClean
        }
        var isClean = false
        var refused: (any Error)?
        _ = await performDeletion { commit in
            do {
                isClean = try await store.forgetMemory(question, choices: chosen) { report in
                    commit?(Set(report.dictationIDs))
                    onCommit(report)
                }
            } catch {
                refused = error
                throw error
            }
        }
        if let refused { throw refused }
        return isClean
    }

    /// Settings › Privacy › Delete All Dictations, Move to Trash (add-trash-everywhere D8).
    func trashAll() async -> DictationsTrashOutcome {
        guard let store else { return .failed }
        unloadPlayer()
        let result: DictationTrashResult?
        do {
            result = try await store.trashAllDictations(at: Date())
        } catch {
            HaloLog.app.notice("history delete failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return .failed
        }
        await everythingChanged()
        return result.map(DictationsTrashOutcome.moved) ?? .nothing
    }

    /// Settings' Undo after Delete All Dictations moved them to Trash. False when nothing came back.
    func undoTrash(changeSetID: String) async -> Bool {
        guard let store else { return false }
        let result: UndoResult
        do {
            result = try await store.undoChangeSet(id: changeSetID, at: Date())
        } catch {
            HaloLog.app.notice("history restore failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
        await everythingChanged()
        return result.state == .undone
    }

    /// Settings › Privacy › Erase Immediately: deletes every dictation and its audio, those in Trash included.
    func deleteAll() async -> DictationDeletion {
        guard let store else { return .failed }
        // The word times are a memory cache only, so they go even if the store refuses.
        timings.removeAll()
        return await performDeletion { _ = try await store.deleteAllDictations(onCommit: $0) }
    }

    private func performDeletion(_ operation: (DictationDeleteCommit?) async throws -> Void) async
        -> DictationDeletion
    {
        // The store calls this synchronously on the main actor after commit, before checkpointing or unlinking.
        @MainActor final class Commit { var ids: Set<String>? }
        let commit = Commit()
        let result: DictationDeletion
        do {
            try await operation { ids in
                commit.ids = ids
                self.evictDeleted(ids)
            }
            result = .finished
        } catch {
            let phase = commit.ids == nil ? "delete" : "delete cleanup"
            let reason = DictationHistory.reason(error)
            HaloLog.app.notice("history \(phase, privacy: .public) failed reason=\(reason, privacy: .public)")
            result = commit.ids == nil ? .failed : .cleanupIncomplete
        }
        if let ids = commit.ids, !ids.isEmpty {
            if ids.count == 1, let id = ids.first {
                await history?.post(.removed(id: id))
            } else {
                await history?.post(.deletedAll)
            }
            await reload()
        }
        return result
    }

    private func evictDeleted(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        loadGeneration += 1
        summaries.removeAll { ids.contains($0.id) }
        var copiedChanged = false
        for id in ids {
            transcriptions[id] = nil
            timings.remove(id)
            recovering.remove(id)
            rowFineness[id] = nil
            copiedTasks.removeValue(forKey: id)?.cancel()
            if copiedIDs.remove(id) != nil { copiedChanged = true }
        }
        if let copiedID, ids.contains(copiedID) { self.copiedID = nil }
        if copiedChanged { environment.onCopiedIDs(copiedIDs) }
        // The deleted recording's audio is unloaded and zeroed, and its word times go (add-transcript-player D6, D9).
        if let loadedID = player.loadedID, ids.contains(loadedID) { unloadPlayer() }
        if let selection, ids.contains(selection) {
            self.selection = nil
            record = nil
        }
        environment.dictationsDeleted(ids)
    }

    private func everythingChanged() async {
        transcriptions = [:]
        selection = nil
        record = nil
        await history?.post(.reloaded)
        await reload()
    }

    /// Undo or Redo AI Edit (D7); Paste Last Transcript follows the shown text when this is the last transcript.
    /// Returns whether the AI edit is now undone, or nil when nothing changed.
    @discardableResult func toggleAIEdit(id: String) async -> Bool? {
        guard let store, let found = try? await store.dictation(id: id), found.correctedText == nil,
            let cleaned = DictationShownText.nonblank(found.cleanedText), cleaned != found.rawText
        else {
            return nil
        }
        let undone = !found.aiEditUndone
        do {
            try await store.setAIEditUndone(id: id, undone)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return nil
        }
        if let session = UUID(uuidString: id), environment.lastTranscriptID() == session {
            let text = undone ? (DictationShownText.nonblank(found.rawText) ?? "") : cleaned
            environment.replaceLastTranscript(session, text)
            environment.lastAIEditChanged(session, undone)
        }
        await history?.post(.changed(id: id))
        await refresh(id: id)
        return undone
    }

    /// Swaps the current and previous transcripts, and registers the same swap as its undo.
    func restorePrevious(id: String) async {
        guard await swapTranscripts(id: id) else { return }
        registerSwap(id: id, actionName: "Restore Previous Transcript")
    }

    // MARK: Titles (add-notes-ai D17)

    /// Remove Halo's Title: the row shows its words again and Halo writes no other title for it. Edit › Undo puts
    /// the title back while the words are still the ones it was written from.
    func removeWrittenTitle(id: String) async {
        guard let removed = await takeTitle(id: id) else { return }
        registerUndo(
            actionName: DictationsCopy.removeWrittenTitle,
            undo: { model in await model.restoreTitle(removed.title, id: id, source: removed.source) },
            redo: { model in _ = await model.takeTitle(id: id) })
    }

    private func takeTitle(id: String) async -> (title: String, source: String)? {
        guard let store else { return nil }
        do {
            guard let source = try await store.titleSource(kind: .dictation, id: id),
                let title = try await store.removeItemTitle(kind: .dictation, id: id)
            else { return nil }
            await history?.post(.changed(id: id))
            await refresh(id: id)
            return (title, source)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return nil
        }
    }

    private func restoreTitle(_ title: String, id: String, source: String) async {
        // With the setting off no title Halo wrote may show, so the removal stands (add-notes-ai D19).
        guard let store, environment.writesTitles() else { return }
        do {
            _ = try await store.restoreItemTitle(title, for: .dictation, id: id, source: source)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        await history?.post(.changed(id: id))
        await refresh(id: id)
    }

    // MARK: Replacements and corrections (add-personalization D10, D11)

    /// Undoes one replacement in the kept text: the original words come back there, a tombstone stops the pair
    /// (not for a snippet), and Paste Last Transcript follows when this is the last dictation. The text already
    /// inserted in the other app stays as it is. Edit › Undo puts the replacement back.
    func undoReplacement(id: String, ordinal: Int) async {
        await undoReplacementsUndoably(id: id, ordinals: [ordinal], actionName: "Restore Spoken Words")
    }

    /// Undo All: every live replacement of the dictation, one after the other, as one Edit › Undo.
    func undoAllReplacements(id: String) async {
        guard let store, let found = try? await store.dictation(id: id) else { return }
        let ordinals = found.replacements.filter { !$0.undone }.map(\.ordinal)
        await undoReplacementsUndoably(id: id, ordinals: ordinals, actionName: "Restore All Spoken Words")
    }

    /// Reads the dictation's mark, undoes `ordinals`, and registers putting the mark back (and doing it again on
    /// Redo) with the window's undo manager.
    private func undoReplacementsUndoably(id: String, ordinals: [Int], actionName: String) async {
        guard let store, let mark = try? await store.replacementMark(dictationID: id),
            await undoReplacements(id: id, ordinals: ordinals)
        else { return }
        await history?.post(.changed(id: id))
        await refresh(id: id)
        registerUndo(
            actionName: actionName,
            undo: { model in await model.restoreReplacements(mark) },
            redo: { model in
                guard await model.undoReplacements(id: id, ordinals: ordinals) else { return }
                await model.history?.post(.changed(id: id))
                await model.refresh(id: id)
            })
    }

    /// Edit › Undo of a replacement Undo: the text, rows and tombstones as they were, Paste Last Transcript with
    /// them, and a rebuilt glossary.
    private func restoreReplacements(_ mark: LocalStore.ReplacementMark) async {
        guard let store else { return }
        let shown: String?
        do {
            shown = try await store.restoreReplacements(mark)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        guard let shown else { return }
        followLastTranscript(id: mark.dictationID, text: shown)
        await environment.personalization()?.rebuild()
        await history?.post(.changed(id: mark.dictationID))
        await refresh(id: mark.dictationID)
    }

    /// True when at least one replacement was undone. The glossary is rebuilt so the tombstones apply to the next
    /// dictation.
    private func undoReplacements(id: String, ordinals: [Int]) async -> Bool {
        guard let store, !ordinals.isEmpty else { return false }
        var shown: String?
        for ordinal in ordinals {
            do {
                if let text = try await store.undoReplacement(dictationID: id, ordinal: ordinal, at: Date()) {
                    shown = text
                }
            } catch {
                HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
                break
            }
        }
        guard let shown else { return false }
        followLastTranscript(id: id, text: shown)
        await environment.personalization()?.rebuild()
        return true
    }

    /// Adds a name on screen from a replacement's popover to the dictionary (D10), as Added by you. Edit › Undo
    /// removes it again, as "Undo Add Word" does in Settings.
    func addToDictionary(term: String) async {
        guard let changeSet = await addWord(term) else { return }
        registerUndo(
            actionName: ChangeMessage.undoName(forKey: "added-word") ?? "",
            undo: { model in
                await model.environment.personalization()?.undo(changeSet)
                model.addedTerms.remove(TermFold.key(term))
                if let selection = model.selection { await model.refresh(id: selection) }
            },
            redo: { model in _ = await model.addWord(term) })
    }

    /// The add itself: the change set, or nil when the word was already there or the write failed.
    private func addWord(_ term: String) async -> String? {
        guard let personal = environment.personalization() else { return nil }
        var changeSet: String?
        do {
            changeSet = try await personal.edit { try await $0.addWord(term: term) }
        } catch StoreError.duplicate {
            // Already in the dictionary: nothing to add.
        } catch {
            return nil
        }
        addedTerms.insert(TermFold.key(term))
        if let selection { await refresh(id: selection) }
        return changeSet
    }

    /// Correct… (D11): stores the corrected text, follows it with Paste Last Transcript, and with Learn from my
    /// corrections on applies the pairs the edit teaches as one change set, shown under the text with Undo. Edit ›
    /// Undo puts the text back as it was and undoes what the correction taught; Redo saves the text again.
    func correct(id: String, text: String) async {
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store, !corrected.isEmpty, let found = try? await store.dictation(id: id), found.state == .done
        else { return }
        let before = found.shownText
        guard corrected != before else { return }
        do {
            try await store.setCorrectedText(id: id, text: corrected)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        followLastTranscript(id: id, text: corrected, corrected: true)
        learned = nil
        if environment.learnFromCorrections(), let personal = environment.personalization() {
            let words = SnapPass.lookupWords(before).union(SnapPass.lookupWords(corrected))
            let pairs = LearnRules.pairs(
                inserted: before, edited: corrected,
                commonWords: environment.commonWords(words, Self.language(found.language)),
                tombstones: environment.glossary().glossary.tombstones)
            if !pairs.isEmpty, let changeSet = try? await personal.learnCorrection(pairs, from: id) {
                learned = Learned(dictationID: id, changeSetID: changeSet, pairs: pairs)
            }
            await learnStyle(of: found, corrected: corrected)
        }
        let taught = learned?.changeSetID
        let previous = found.correctedText
        registerUndo(
            actionName: "Correction",
            undo: { model in
                await model.setCorrection(id: id, text: previous, shown: before)
                await model.learnStyle(of: found, corrected: previous ?? found.cleanedText)
                if let taught {
                    if model.learned?.changeSetID == taught { model.learned = nil }
                    await model.environment.personalization()?.undo(taught)
                }
            },
            redo: { model in await model.setCorrection(id: id, text: corrected, shown: corrected) })
        await history?.post(.changed(id: id))
        await refresh(id: id)
    }

    /// What the correction says about punctuation and capitals in that kind of writing
    /// (add-writing-styles-and-languages D8): codes, read against the text as Halo cleaned it. The latest text of the
    /// dictation counts, so an Undo of the correction takes back what it said.
    private func learnStyle(of found: DictationRecord, corrected: String) async {
        // Raw words carry the speech engine's punctuation, and a snippet's text is the owner's own.
        guard let settings = cleanup?.settings, let personal = environment.personalization(),
            found.cleanupModel != nil, !found.aiEditUndone,
            !found.replacements.contains(where: { $0.kind == .snippet })
        else { return }
        let signs =
            environment.learnFromCorrections()
            ? settings.correctionSigns(
                bundleID: found.bundleID, cleaned: found.cleanedText, corrected: corrected,
                language: Self.language(found.language))?.signs : nil
        await personal.correctionStyle(
            signs ?? [], kind: settings.writingKind(bundleID: found.bundleID), of: found.id)
    }

    /// Edit › Undo and Redo of Correct…: stores `text` (nil for no correction) and follows `shown` with Paste Last
    /// Transcript.
    private func setCorrection(id: String, text: String?, shown: String) async {
        guard let store else { return }
        do {
            try await store.setCorrectedText(id: id, text: text)
        } catch {
            HaloLog.app.notice("history edit failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        followLastTranscript(id: id, text: shown, corrected: text != nil)
        await history?.post(.changed(id: id))
        await refresh(id: id)
    }

    /// True when `id` is a transcribed dictation with text, which Correct… can edit.
    func canCorrect(id: String) -> Bool {
        summaries.first { $0.id == id }.map { $0.state == .done && !$0.preview.isEmpty } ?? false
    }

    /// Correct… from a menu (the row menu, Edit › Correct Dictation…): selects `id`, and its detail opens the sheet
    /// once it shows (D11). The caller pushes the detail.
    func requestCorrect(id: String) {
        guard canCorrect(id: id) else { return }
        pendingCorrect = id
        Task { await select(id: id) }
    }

    /// The learned line's Undo: the journal's Undo of that change set. The corrected text stays.
    func undoLearned() async {
        guard let shown = learned else { return }
        learned = nil
        await environment.personalization()?.undo(shown.changeSetID)
    }

    /// Paste Last Transcript gets `text` when `id` is the last dictation.
    private func followLastTranscript(id: String, text: String, corrected: Bool? = nil) {
        if let session = UUID(uuidString: id), environment.lastTranscriptID() == session {
            if let corrected { environment.lastCorrectionChanged(session, corrected) }
            environment.replaceLastTranscript(session, text)
        }
    }

    // MARK: Internals

    private func loadRecord() async {
        guard let store, let selection else {
            record = nil
            detailFineness = nil
            preparePlayer(nil)
            return
        }
        var found: DictationRecord?
        do {
            found = try await store.dictation(id: selection)
        } catch {
            return
        }
        found?.writtenTitle = await writtenTitle(of: selection, store: store)
        guard selection == self.selection else { return }
        let fineness: DictationFineness? =
            if let found, found.state == .done {
                await Self.measure(raw: found.rawText, shown: found.shownText)
            } else {
                nil
            }
        guard selection == self.selection else { return }
        if let found, found.state == .done, found.hasAudio {
            await refreshRetryOptions(language: found.language, engine: found.engine)
            // While a model loads, each selection asks the service again, so a newer selection can finish first.
            guard selection == self.selection else { return }
        }
        record = found
        detailFineness = fineness
        preparePlayer(found)
    }

    @discardableResult
    private func runTranscription(id: String, engine: SpeechEngineID?, announces: Bool = true) async
        -> DictationTextFields?
    {
        func announce(_ text: String) { if announces { environment.announce(text) } }
        // Marked running before the first await, so a second request for this item is refused at once.
        guard let store, !isRunning(id) else { return nil }
        let previous = transcriptions[id]
        transcriptions[id] = .running
        guard let found = try? await store.dictation(id: id), let recordingID = found.recordingID, found.hasAudio,
            !found.audioUnreadable
        else {
            transcriptions[id] = previous
            return nil
        }
        let failedName = engine?.displayName ?? found.engine.flatMap(SpeechEngineID.init)?.displayName ?? "Halo"
        announce(DictationsCopy.transcribing)
        let language = Self.language(found.language)
        var result = Result<Transcript, DictationRetry.Failure>.failure(.noAudio)
        let lent = player.loadedID == id ? player.audio : nil
        if let lent {
            // The shown detail's recording is already decrypted in memory: lend it instead of a second read (D9).
            result = await retry.transcribe(audio: lent, language: language, engine: engine)
        }
        // Nothing to lend, or another dictation was opened and the lent recording was zeroed: read it for this pass.
        if lent?.isUnloaded ?? true, result == .failure(.noAudio),
            let samples = try? await store.readSampleBuffer(recordingID: recordingID)
        {
            let own = DecryptedAudio(samples: samples)
            result = await retry.transcribe(audio: own, language: language, engine: engine)
            own.unload()
        }
        guard case .success(let transcript) = result,
            !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            transcriptions[id] = .failed(engine: failedName)
            announce(DictationsCopy.retryFailed(engine: failedName))
            await loadRecord()
            return nil
        }
        // The current dictionary and snippets apply, with no names on screen and no boosting (D23).
        let fields = await DictationRetryCleanup.fields(
            transcript, bundleID: found.bundleID, cleanup: cleanup,
            vocabulary: RetryVocabulary(
                glossary: environment.glossary(), snippets: environment.snippets(),
                commonWords: environment.commonWords))
        do {
            if found.state == .done {
                try await store.retryDictation(id: id, fields: fields)
                registerSwap(id: id, actionName: "Retry")
            } else {
                // False when launch recovery stored text first; that transcript stands and the row is re-read.
                let audioExpiresAt = DictationHistory.windows(settings, start: found.createdAt).audioExpiresAt
                guard try await store.setDictationText(id: id, fields: fields, audioExpiresAt: audioExpiresAt) else {
                    transcriptions[id] = nil
                    await refresh(id: id)
                    return nil
                }
            }
        } catch {
            HaloLog.app.notice("history retry failed reason=\(DictationHistory.reason(error), privacy: .public)")
            transcriptions[id] = .failed(engine: failedName)
            announce(DictationsCopy.retryFailed(engine: failedName))
            await loadRecord()
            return nil
        }
        transcriptions[id] = nil
        if learned?.dictationID == id { learned = nil }
        announce(DictationsCopy.transcribed)
        await history?.post(.changed(id: id))
        await refresh(id: id)
        return fields
    }

    /// Swaps the current and previous transcripts in the store. False when there was nothing to swap.
    @discardableResult private func swapTranscripts(id: String) async -> Bool {
        guard let store else { return false }
        do {
            guard try await store.restorePreviousTranscript(id: id) else { return false }
        } catch {
            HaloLog.app.notice("history restore failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
        await history?.post(.changed(id: id))
        await refresh(id: id)
        return true
    }

    /// A swap is its own inverse, so Undo and Redo both swap again. The inverse is registered inside the handler,
    /// before it returns, so `UndoManager` files it as the redo while undoing (and as the undo while redoing); the
    /// store follows in a task. Two swaps cancel out in any order.
    private func registerSwap(id: String, actionName: String) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerSwap(id: id, actionName: actionName)
                _ = Task { await model.swapTranscripts(id: id) }
            }
        }
        undoManager.setActionName(actionName)
    }

    /// Registers `undo` with the window's undo manager, and `redo` as its inverse: each handler registers the other
    /// before it returns, so `UndoManager` files it as the redo while undoing (and as the undo while redoing), and the
    /// store follows in a task, as `registerSwap` does.
    private func registerUndo(
        actionName: String, undo: @escaping @MainActor (DictationsModel) async -> Void,
        redo: @escaping @MainActor (DictationsModel) async -> Void
    ) {
        guard let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.registerUndo(actionName: actionName, undo: redo, redo: undo)
                _ = Task { await undo(model) }
            }
        }
        undoManager.setActionName(actionName)
    }

    // MARK: Pure helpers

    /// Posts `text` to VoiceOver as an announcement, as the floating bar's notices do.
    static func postAnnouncement(_ text: String) {
        NSAccessibility.post(
            element: NSApplication.shared, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Fineness of the shown text against the raw text, measured off the main actor (D6).
    nonisolated static func measure(raw: String, shown: String) async -> DictationFineness? {
        await Task.detached(priority: .userInitiated) {
            Fineness.measure(raw: raw, output: shown).map {
                DictationFineness(
                    perMille: $0.perMille, line: $0.line, compactLine: $0.compactLine, popover: $0.popover)
            }
        }.value
    }

    nonisolated static func outcome(_ code: DictationOutcomeCode) -> DictationItemOutcome {
        switch code {
        case .inserted: .inserted
        case .insertedUnverified: .insertedUnverified
        case .copied: .copied
        case .held: .held
        case .cancelled: .cancelled
        case .failed: .failed
        case .recovered: .recovered
        }
    }

    nonisolated static func kind(_ kind: Replacement.Kind) -> DictationReplacementKind {
        switch kind {
        case .ctc: .ctc
        case .exact: .exact
        case .alias: .alias
        case .fuzzy: .fuzzy
        case .snippet: .snippet
        }
    }

    nonisolated static func source(_ source: Replacement.Source) -> DictationReplacementSource {
        switch source {
        case .dictionary: .dictionary
        case .screen: .screen
        case .learned: .learned
        case .snippet: .snippet
        }
    }

    nonisolated static func language(_ raw: String?) -> DictationLanguage {
        raw.flatMap(DictationLanguage.init(rawValue:)) ?? .en
    }

    nonisolated static func optionsKey(language: String?, engine: String?) -> String {
        "\(language ?? "")|\(engine ?? "")"
    }

    nonisolated static func chordName(
        key: DictationKey, globeFree: Bool, controlOption: Bool, voiceOverRunning: Bool
    ) -> String? {
        if key == .controlOption && voiceOverRunning { return nil }
        return key == .fn && !globeFree && controlOption && !voiceOverRunning ? "Control and Option" : key.displayName
    }
}
