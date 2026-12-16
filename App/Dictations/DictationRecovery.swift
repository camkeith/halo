import Foundation
import HaloCore
import HaloData
import HaloPlatform
import Observation

/// The store operations launch recovery uses. `LocalStore` conforms; its `open()` already turned every interrupted
/// journal into a recovered, untranscribed dictation (D4).
protocol DictationRecoveryStore: Sendable {
    var lastRecoveryCounts: DictationRecoveryCounts { get async }
    func recoveredDictationIDs() async throws -> [String]
    func dictation(id: String) async throws -> DictationRecord?
    func readSamples(recordingID: String) async throws -> [Float]
    func setDictationText(id: String, fields: DictationTextFields, audioExpiresAt: Date?) async throws -> Bool
}

extension LocalStore: DictationRecoveryStore {}

/// Transcribes the dictations an interrupted launch left behind (add-dictation-history D4), in creation order, once
/// the speech service has an engine for each one's language, with the engine dictation would use (`DictationRetry`). An
/// item whose language gets no engine (none is loading) stays untranscribed with Transcribe offered, and the batch
/// moves on. Each pass is announced with `transcribing` and ends with `changed`, so Dictations shows the Writing
/// motion and offers no other transcription meanwhile. Recovered text is only stored: this type has no inserter and
/// no controller, so it never types and never becomes the last transcript. When the batch transcribed at least one
/// item it posts one `recoveredNotice`.
@MainActor @Observable final class DictationRecovery {
    /// True from a launch that recovered dictations until the Dictations section is next shown, by any path.
    private(set) var hasUnseenRecovered = false
    /// The newest dictation this launch recovered, which the status item's Recovered Dictations selects.
    private(set) var newestRecoveredID: String?

    /// How long to wait before asking the speech service again, doubling up to `maximumWait`.
    static let firstWait = Duration.seconds(2)
    static let maximumWait = Duration.seconds(60)

    @ObservationIgnored private let store: any DictationRecoveryStore
    @ObservationIgnored private let retry: DictationRetry
    @ObservationIgnored private let history: DictationHistory
    @ObservationIgnored private let settings: DictationHistorySettings
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var deletedDuringRecovery: Set<String>? = []
    @ObservationIgnored private var recoveredIDs: [String] = []
    @ObservationIgnored private var hasShownDictations = false
    /// Cleans a recovered dictation's words (add-dictation-cleanup D11); nil keeps them as transcribed.
    @ObservationIgnored private let cleanup: DictationRetryCleanup?
    /// The current dictionary and snippets applied to a recovered transcript, as Retry applies them
    /// (add-personalization D23). The default keeps the words as they are.
    @ObservationIgnored private let vocabulary: @MainActor () -> RetryVocabulary

    init(
        store: any DictationRecoveryStore, retry: DictationRetry, history: DictationHistory,
        settings: DictationHistorySettings, clock: any Clock<Duration> = ContinuousClock(),
        cleanup: DictationRetryCleanup? = nil,
        vocabulary: @escaping @MainActor () -> RetryVocabulary = { RetryVocabulary() }
    ) {
        self.store = store
        self.retry = retry
        self.history = history
        self.settings = settings
        self.clock = clock
        self.cleanup = cleanup
        self.vocabulary = vocabulary
    }

    /// The Dictations section was shown.
    func markSeen() {
        hasShownDictations = true
        hasUnseenRecovered = false
    }

    func dictationsDeleted(_ ids: Set<String>) {
        deletedDuringRecovery?.formUnion(ids)
        recoveredIDs.removeAll { ids.contains($0) }
        if let newestRecoveredID, ids.contains(newestRecoveredID) {
            self.newestRecoveredID = recoveredIDs.last
            if recoveredIDs.isEmpty { hasUnseenRecovered = false }
        }
    }

    /// Transcribes every recovered dictation still waiting for text. Returns when the batch ends or the task is
    /// cancelled.
    func run() async {
        defer { deletedDuringRecovery = nil }
        if await store.lastRecoveryCounts.recovered > 0 { hasUnseenRecovered = !hasShownDictations }
        let ids: [String]
        do {
            ids = try await store.recoveredDictationIDs().filter { deletedDuringRecovery?.contains($0) != true }
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        recoveredIDs = ids
        newestRecoveredID = ids.last
        if ids.isEmpty { hasUnseenRecovered = false }
        var transcribed: [String] = []
        for id in ids {
            guard !Task.isCancelled else { return }
            if await transcribe(id) { transcribed.append(id) }
        }
        let surviving = transcribed.filter { deletedDuringRecovery?.contains($0) != true }
        guard let newest = surviving.last else { return }
        newestRecoveredID = newest
        hasUnseenRecovered = !hasShownDictations
        await history.post(.recoveredNotice(count: surviving.count, newestID: newest))
    }

    /// One recovered dictation; false leaves it as it is (Transcribe stays offered while it is untranscribed).
    private func transcribe(_ id: String) async -> Bool {
        let record: DictationRecord
        let samples: [Float]
        do {
            // The user may have transcribed it from Dictations while an earlier item was being recovered.
            guard let found = try await store.dictation(id: id), found.state == .untranscribed,
                let recordingID = found.recordingID, !found.audioUnreadable
            else { return false }
            record = found
            guard await waitForEngine(Self.language(record)) else { return false }
            samples = try await store.readSamples(recordingID: recordingID)
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
        await history.post(.transcribing(id: id))
        let stored = await transcribeAndStore(id, record: record, samples: samples)
        await history.post(.changed(id: id))
        return stored
    }

    private func transcribeAndStore(_ id: String, record: DictationRecord, samples: [Float]) async -> Bool {
        // The retry logs its own outcome line.
        let result = await retry.transcribe(samples: samples, language: Self.language(record), engine: nil)
        guard case .success(let transcript) = result else { return false }
        let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            HaloLog.app.notice("history recovery failed reason=noWords")
            return false
        }
        let fields = await DictationRetryCleanup.fields(
            transcript, bundleID: record.bundleID, cleanup: cleanup, vocabulary: vocabulary())
        do {
            // False when another pass stored text first; that one stands.
            return try await store.setDictationText(
                id: id, fields: fields,
                audioExpiresAt: DictationHistory.windows(settings, start: record.createdAt).audioExpiresAt)
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
    }

    /// Waits until the speech service has an engine for `language`. False when the task is cancelled first, or when
    /// none can arrive (the service answered and no model is loading).
    private func waitForEngine(_ language: DictationLanguage) async -> Bool {
        var wait = Self.firstWait
        while await retry.automaticEngine(for: language) == nil {
            guard await retry.engineMayArrive() else { return false }
            do { try await clock.sleep(for: wait, tolerance: nil) } catch { return false }
            wait = min(wait * 2, Self.maximumWait)
        }
        return true
    }

    /// The session's language; English when a row has none (a dictation from before v3 is never recovered).
    private static func language(_ record: DictationRecord) -> DictationLanguage {
        record.language.flatMap(DictationLanguage.init(rawValue:)) ?? .en
    }
}

/// Opens once: the recovered notice shows at most once per launch, however many notice events arrive (D4).
struct OnceGate {
    private(set) var opened = false

    /// True the first time only.
    mutating func take() -> Bool {
        guard !opened else { return false }
        opened = true
        return true
    }
}
