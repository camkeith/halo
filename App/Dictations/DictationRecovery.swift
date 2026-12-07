import Foundation
import HaloCore
import HaloData
import Observation

/// The store operations launch recovery uses. `LocalStore` conforms; its `open()` already turned every interrupted
/// journal into a recovered, untranscribed dictation (D4).
protocol DictationRecoveryStore: Sendable {
    var lastRecoveryCounts: DictationRecoveryCounts { get async }
    func recoveredDictationIDs() async throws -> [String]
    func dictation(id: String) async throws -> DictationRecord?
    func readSamples(recordingID: String) async throws -> [Float]
    func setDictationText(id: String, fields: DictationTextFields) async throws
}

extension LocalStore: DictationRecoveryStore {}

/// Transcribes the dictations an interrupted launch left behind (add-dictation-history D4), in creation order, once
/// the speech service has an engine for each one's language, with Automatic routing through `DictationRetry`.
/// Recovered text is only stored: this type has no inserter and no controller, so it never types and never becomes
/// the last transcript. When the batch transcribed at least one item it posts one `recoveredNotice`.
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
    @ObservationIgnored private let clock: any Clock<Duration>

    init(
        store: any DictationRecoveryStore, retry: DictationRetry, history: DictationHistory,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.store = store
        self.retry = retry
        self.history = history
        self.clock = clock
    }

    /// The Dictations section was shown.
    func markSeen() {
        hasUnseenRecovered = false
    }

    /// Transcribes every recovered dictation still waiting for text. Returns when the batch ends or the task is
    /// cancelled.
    func run() async {
        if await store.lastRecoveryCounts.recovered > 0 { hasUnseenRecovered = true }
        let ids: [String]
        do {
            ids = try await store.recoveredDictationIDs()
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return
        }
        newestRecoveredID = ids.last
        var transcribed: [String] = []
        for id in ids {
            guard !Task.isCancelled else { return }
            if await transcribe(id) {
                transcribed.append(id)
                await history.post(.changed(id: id))
            }
        }
        guard let newest = transcribed.last else { return }
        hasUnseenRecovered = true
        await history.post(.recoveredNotice(count: transcribed.count, newestID: newest))
    }

    /// One recovered dictation; false leaves it untranscribed (Transcribe stays offered).
    private func transcribe(_ id: String) async -> Bool {
        let record: DictationRecord
        let samples: [Float]
        do {
            guard let found = try await store.dictation(id: id), let recordingID = found.recordingID,
                !found.audioUnreadable
            else { return false }
            record = found
            guard await waitForEngine(Self.language(record)) else { return false }
            samples = try await store.readSamples(recordingID: recordingID)
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
        // The retry logs its own outcome line.
        let result = await retry.transcribe(samples: samples, language: Self.language(record), engine: nil)
        guard case .success(let transcript) = result else { return false }
        let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            HaloLog.app.notice("history recovery failed reason=noWords")
            return false
        }
        do {
            try await store.setDictationText(
                id: id,
                fields: DictationTextFields(
                    rawText: words, engine: transcript.engine.rawValue, language: transcript.language.rawValue,
                    audioMilliseconds: nil, decodeMilliseconds: transcript.decodeMilliseconds))
            return true
        } catch {
            HaloLog.app.notice("history recovery failed reason=\(DictationHistory.reason(error), privacy: .public)")
            return false
        }
    }

    /// Waits until the speech service has an engine for `language`; false when the task is cancelled first.
    private func waitForEngine(_ language: DictationLanguage) async -> Bool {
        var wait = Self.firstWait
        while await retry.automaticEngine(for: language) == nil {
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
