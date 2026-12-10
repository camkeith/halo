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
    func readSamples(recordingID: String) async throws -> [Float]
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool
    func retryDictation(id: String, fields: DictationTextFields) async throws
    func restorePreviousTranscript(id: String) async throws -> Bool
    func setAIEditUndone(id: String, _ undone: Bool) async throws
    func deleteDictation(id: String, onCommit: DictationDeleteCommit?) async throws
    func deleteAllDictations(onCommit: DictationDeleteCommit?) async throws -> Set<String>
}

extension LocalStore: DictationsStore {}

/// The live Dictations section (add-dictation-history D7 to D10, D14): loads every stored summary (in pages of 200,
/// so the whole list is in memory) and the selected record, and maps them to
/// `DictationsViewState`. A change to one dictation re-reads that row only; a full reload runs on attach, Delete All
/// and retention sweeps. It performs the section's actions against the store, the player, the retry engine and the
/// pasteboard. Fineness is measured off the main actor. Nothing here logs text.
@MainActor @Observable final class DictationsModel {
    /// What the model reads from the rest of the app. Tests pass fixed values.
    struct Environment {
        /// The active dictation chord's spoken name ("Fn", "Control and Option").
        var chord: @MainActor () -> String = { "Fn" }
        /// The controller's last transcript session, for Paste Last Transcript (D7).
        var lastTranscriptID: @MainActor () -> UUID? = { nil }
        var replaceLastTranscript: @MainActor (UUID, String) -> Void = { _, _ in }
        var dictationsDeleted: @MainActor (Set<String>) -> Void = { _ in }
        /// The last transcript's AI edit was undone (true) or redone, so the notch's More menu offers the other
        /// (improve-notch-island D13).
        var lastAIEditChanged: @MainActor (UUID, Bool) -> Void = { _, _ in }
        var openPrivacySettings: @MainActor () -> Void = {}
        var openDiagnostics: @MainActor () -> Void = {}
        /// True while a dictation is capturing, so replay never starts into the microphone (D8).
        var isCapturing: @MainActor () -> Bool = { false }
        var clock: @MainActor () -> DictationsClock = { .current() }
        /// Speaks a result to VoiceOver: a copy, a failed delete, and a transcription starting and ending.
        var announce: @MainActor (String) -> Void = DictationsModel.postAnnouncement
    }

    /// How long Copy reads "Copied".
    static let copiedSeconds = Duration.seconds(1)

    static let pageSize = 200

    private(set) var summaries: [DictationSummary] = []
    private(set) var selection: String?
    private(set) var record: DictationRecord?
    /// The dictation whose Copy reads "Copied" for a moment.
    private(set) var copiedID: String?
    /// The dictation whose last delete failed.
    private(set) var deleteFailedID: String?
    /// Retries and transcriptions running or failed, by dictation id.
    private(set) var transcriptions: [String: DictationTranscription] = [:]
    /// Dictations launch recovery is transcribing now (D4).
    private(set) var recovering: Set<String> = []
    /// False until the first load ends; the store being nil after `attach` means the library is locked.
    private var loaded = false
    private var rowFineness: [String: DictationFineness] = [:]
    private var detailFineness: DictationFineness?
    /// Retry engines by "language|engine", refreshed with each load.
    private var retryOptions: [String: [SpeechEngineID]] = [:]

    /// The window's undo manager, for "Undo Retry" (D9). Set by the host.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var store: (any DictationsStore)?
    @ObservationIgnored private var attached = false
    @ObservationIgnored private let retry: DictationRetry
    @ObservationIgnored private let player: DictationPlayer
    @ObservationIgnored private let history: DictationHistory?
    @ObservationIgnored private let pasteboard: any PasteboardWriting
    @ObservationIgnored private let settings: DictationHistorySettings
    @ObservationIgnored private let environment: Environment
    /// Cleans a retry's words (add-dictation-cleanup D11); nil keeps them as transcribed.
    @ObservationIgnored private let cleanup: DictationRetryCleanup?
    @ObservationIgnored private var changes: Task<Void, Never>?
    /// Bumped by each load, so an older load that ends late does not overwrite a newer one.
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var reloadsInFlight = 0

    init(
        retry: DictationRetry, player: DictationPlayer, history: DictationHistory?, pasteboard: any PasteboardWriting,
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
    }

    isolated deinit {
        changes?.cancel()
    }

    // MARK: Store and changes

    /// The open library, or nil when it could not be opened (the locked state, R3). Loads the first pages.
    func attach(_ store: (any DictationsStore)?) async {
        self.store = store
        attached = true
        await reload()
    }

    /// Follows the history's change stream until the model goes away.
    func start() {
        guard changes == nil, let history else { return }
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
                case .recoveredNotice: break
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
        guard generation == loadGeneration else { return }
        summaries = all
        rowFineness = fineness
        retryOptions = options
        loaded = true
        // The detail column is never blank while rows exist: the newest is selected when nothing (or a deleted
        // row) was.
        if selection.map({ id in !all.contains { $0.id == id } }) ?? true { selection = all.first?.id }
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
        let summary: DictationSummary?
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
            let key = Self.optionsKey(language: summary.language, engine: summary.engine)
            if retryOptions[key] == nil {
                retryOptions[key] = await engineOptions(language: summary.language, engine: summary.engine)
            }
        }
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

    private func fineness(of id: String, store: any DictationsStore) async -> DictationFineness? {
        guard let full = try? await store.dictation(id: id) else { return nil }
        return await Self.measure(raw: full.rawText, shown: full.shownText)
    }

    private func engineOptions(language: String?, engine: String?) async -> [SpeechEngineID] {
        await retry.retryOptions(language: Self.language(language), current: engine.flatMap(SpeechEngineID.init))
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
        let rowDates: [Date]? = !loaded ? nil : store == nil ? [] : summaries.map(\.createdAt)
        return (rowFineness, settings.showFineness, rowDates)
    }

    /// The section, ready to draw.
    var state: DictationsViewState {
        let clock = environment.clock()
        let availability: DictationsAvailability =
            if !loaded { .loading } else if store == nil { .libraryLocked } else if settings.keep == .off {
                .historyOff
            } else { .ready }
        let rows = summaries.map(rowInput)
        return DictationsViewState.build(
            rows: rows, selection: selection, detail: record.map(detailInput), availability: availability,
            chord: environment.chord(),
            keepWindow: settings.keep.seconds == nil ? nil : settings.keep.title,
            showFineness: settings.showFineness, clock: clock)
    }

    /// The actions the views send, each running its async work in a task.
    var actions: DictationsActions {
        DictationsActions(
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
            openDiagnostics: { [weak self] in self?.environment.openDiagnostics() })
    }

    private func rowInput(_ summary: DictationSummary) -> DictationRowInput {
        let done = summary.state == .done
        return DictationRowInput(
            id: summary.id, createdAt: summary.createdAt, preview: done ? summary.preview : "",
            appName: summary.appName, audioMilliseconds: summary.audioMilliseconds,
            status: done ? .done : .untranscribed, outcome: summary.outcome.map(Self.outcome),
            recovered: summary.recovered, fineness: rowFineness[summary.id], canPlay: summary.hasAudio,
            retryEngines: done && summary.hasAudio ? engines(language: summary.language, engine: summary.engine) : [],
            aiEditUndone: summary.cleanedDiffers ? summary.aiEditUndone : nil,
            transcribing: isRunning(summary.id))
    }

    private func detailInput(_ record: DictationRecord) -> DictationDetailInput {
        let done = record.state == .done
        let engine = record.engine.flatMap(SpeechEngineID.init)
        let playing = player.loadedID == record.id
        return DictationDetailInput(
            id: record.id, createdAt: record.createdAt, rawText: record.rawText, cleanedText: record.cleanedText,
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
            copied: copiedID == record.id, deleteFailed: deleteFailedID == record.id)
    }

    private func engines(language: String?, engine: String?) -> [DictationEngineOption] {
        (retryOptions[Self.optionsKey(language: language, engine: engine)] ?? []).map {
            DictationEngineOption(id: $0.rawValue, name: $0.displayName)
        }
    }

    private func audio(_ record: DictationRecord) -> DictationAudio {
        if record.audioUnreadable { return .unreadable }
        if record.hasAudio { return .available }
        guard record.state == .done else { return .unreadable }
        if settings.audio == .untilTranscribed { return .deletedWhenTranscribed }
        let window = settings.audio == .sameAsDictations ? settings.keep.title : settings.audio.title
        return .deletedAfter(window)
    }

    private func languageName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return environment.clock().locale.localizedString(forLanguageCode: raw)?.capitalized ?? raw
    }

    // MARK: Actions

    func select(id: String?) async {
        guard id != selection else { return }
        // Also cancels a play still reading its audio (its player generation no longer matches).
        if player.loadedID != id { player.stop() }
        selection = id
        await loadRecord()
    }

    /// Plays `id`. Reading and decrypting the audio can wait behind other store work, so the play is dropped when the
    /// player stopped meanwhile (a selection change, a closed window, or `willCapture`) or a dictation is capturing.
    func play(id: String) async {
        guard !environment.isCapturing() else { return }
        if player.loadedID == id {
            player.play(id: id, samples: [])
            return
        }
        let ticket = player.generation
        guard let store, let found = try? await store.dictation(id: id), let recordingID = found.recordingID,
            found.hasAudio
        else { return }
        do {
            let samples = try await store.readSamples(recordingID: recordingID)
            guard player.generation == ticket, !environment.isCapturing() else { return }
            player.play(id: id, samples: samples)
        } catch {
            HaloLog.app.error(
                "history playback failed reason=\(DictationHistory.reason(error), privacy: .public)")
        }
    }

    /// The window closed or a dictation is about to start (D8).
    func stopPlayback() {
        player.stop()
    }

    /// Transcribes the stored audio with `engine` and keeps the replaced transcript for Restore (D9).
    func retry(id: String, engine: String) async {
        guard let chosen = SpeechEngineID(rawValue: engine) else { return }
        await runTranscription(id: id, engine: chosen)
    }

    /// The first transcription of an untranscribed dictation, with Automatic routing.
    func transcribe(id: String) async {
        await runTranscription(id: id, engine: nil)
    }

    /// The notice's in-place Retry (improve-notch-island D10, D16): the same history pass with Automatic routing,
    /// silent here because `NoticeCenter` announces its result. The stored dictation on success, nil on failure.
    func retryInPlace(id: String) async -> DictationRecord? {
        guard let fields = await runTranscription(id: id, engine: nil, announces: false),
            transcriptions[id] == nil, let store, let record = try? await store.dictation(id: id),
            transcriptions[id] == nil, record.state == .done, !record.aiEditUndone,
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
        guard case .written = pasteboard.writePlain(text, markers: false) else {
            if copiedID == id { copiedID = nil }
            return
        }
        copiedID = id
        environment.announce(DictationsCopy.copied)
        Task { [weak self] in
            try? await Task.sleep(for: Self.copiedSeconds)
            if self?.copiedID == id { self?.copiedID = nil }
        }
    }

    @discardableResult func delete(id: String) async -> DictationDeletion? {
        guard let store, !isRunning(id) else { return nil }
        let result = await performDeletion { try await store.deleteDictation(id: id, onCommit: $0) }
        switch result {
        case .failed:
            deleteFailedID = id
            environment.announce(DictationsCopy.deleteFailed)
        case .cleanupIncomplete: environment.announce(DictationsCopy.deleteCleanupIncomplete)
        case .finished: break
        }
        return result
    }

    /// Settings › Privacy › Delete All Dictations.
    func deleteAll() async -> DictationDeletion {
        guard let store else { return .failed }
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
        for id in ids {
            transcriptions[id] = nil
            recovering.remove(id)
            rowFineness[id] = nil
        }
        if let copiedID, ids.contains(copiedID) { self.copiedID = nil }
        if let deleteFailedID, ids.contains(deleteFailedID) { self.deleteFailedID = nil }
        if let loadedID = player.loadedID, ids.contains(loadedID) { player.stop() }
        if let selection, ids.contains(selection) {
            self.selection = nil
            record = nil
        }
        environment.dictationsDeleted(ids)
    }

    /// Undo or Redo AI Edit (D7); Paste Last Transcript follows the shown text when this is the last transcript.
    /// Returns whether the AI edit is now undone, or nil when nothing changed.
    @discardableResult func toggleAIEdit(id: String) async -> Bool? {
        guard let store, let found = try? await store.dictation(id: id), found.cleanedText != found.rawText else {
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
            environment.replaceLastTranscript(session, undone ? found.rawText : found.cleanedText)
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

    // MARK: Internals

    private func loadRecord() async {
        guard let store, let selection else {
            record = nil
            detailFineness = nil
            return
        }
        let found: DictationRecord?
        do {
            found = try await store.dictation(id: selection)
        } catch {
            return
        }
        guard selection == self.selection else { return }
        let fineness: DictationFineness? =
            if let found, found.state == .done {
                await Self.measure(raw: found.rawText, shown: found.shownText)
            } else {
                nil
            }
        guard selection == self.selection else { return }
        if let found, found.state == .done, found.hasAudio {
            let key = Self.optionsKey(language: found.language, engine: found.engine)
            if retryOptions[key] == nil {
                retryOptions[key] = await retry.retryOptions(
                    language: Self.language(found.language), current: found.engine.flatMap(SpeechEngineID.init))
            }
        }
        record = found
        detailFineness = fineness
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
        let result: Result<Transcript, DictationRetry.Failure>
        do {
            let samples = try await store.readSamples(recordingID: recordingID)
            result = await retry.transcribe(samples: samples, language: Self.language(found.language), engine: engine)
        } catch {
            result = .failure(.noAudio)
        }
        guard case .success(let transcript) = result,
            !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            transcriptions[id] = .failed(engine: failedName)
            announce(DictationsCopy.retryFailed(engine: failedName))
            await loadRecord()
            return nil
        }
        let fields = await DictationRetryCleanup.fields(transcript, bundleID: found.bundleID, cleanup: cleanup)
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

    nonisolated static func language(_ raw: String?) -> DictationLanguage {
        raw.flatMap(DictationLanguage.init(rawValue:)) ?? .en
    }

    nonisolated static func optionsKey(language: String?, engine: String?) -> String {
        "\(language ?? "")|\(engine ?? "")"
    }

    /// The chord the empty state names, by onboarding's rule: Fn when the Globe key is free, Control and Option
    /// otherwise; a remapped key by its own name.
    nonisolated static func chordName(key: DictationKey, globeFree: Bool) -> String {
        switch key {
        case .fn: globeFree ? "Fn" : "Control and Option"
        case .rightOption: "Right Option"
        case .rightCommand: "Right Command"
        }
    }
}
