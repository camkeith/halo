import Foundation
import HaloData
import HaloUI

/// The store reads the shelf needs. `LocalStore` conforms; tests pass a counting double.
protocol RecentDictationsStore: Sendable {
    func dictationSummaries(before: DictationSummary?, limit: Int) async throws -> [DictationSummary]
    func dictationSummary(id: String) async throws -> DictationSummary?
}

extension LocalStore: RecentDictationsStore {}

/// The notch's four most recent dictations, kept in memory for the shelf (improve-notch-island D14, D15, D25). It
/// reads the store only on attach and on a history change, never when the hub opens. It maps each
/// `DictationSummary` into HaloUI's `NotchShelfRow`, and an outcome code it does not know becomes nil, so the
/// shelf shows no words for it. When the last dictation is deleted it tells the renderer at once.
@MainActor final class RecentDictationsCache {
    static let limit = 4

    private(set) var rows: [NotchShelfRow] = []
    private var store: (any RecentDictationsStore)?
    /// A newer attachment or history refresh supersedes results still in flight.
    private var revision: UInt64 = 0
    /// A bulk change still needs a lookup if a newer event supersedes its refresh.
    private var needsLastLookup = false
    /// The last transcript's session, whose deletion clears the dial's words.
    private let lastSession: @MainActor () -> UUID?
    /// The rows changed.
    var onRows: @MainActor ([NotchShelfRow]) -> Void = { _ in }
    /// The last dictation left the store.
    var onLastDeleted: @MainActor (UUID) -> Void = { _ in }

    init(lastSession: @escaping @MainActor () -> UUID?) {
        self.lastSession = lastSession
    }

    /// Retire previous reads and previews before a new attachment can yield to the store.
    func beginAttachment(_ store: (any RecentDictationsStore)?) -> UInt64 {
        self.store = store
        revision &+= 1
        let current = revision
        needsLastLookup = false
        publish([])
        return current
    }

    /// Evict an explicit removal before yielding to either the shelf read or the library reload (D14).
    func record(_ change: DictationHistoryChange) -> UInt64? {
        switch change {
        case .transcribing, .recoveredNotice, .notSaved: return nil
        case .changed, .removed, .deletedAll, .reloaded: revision &+= 1
        }
        let current = revision
        switch change {
        case .removed(let id):
            publish(rows.filter { $0.id != id })
            if let session = lastSession(), DictationHistory.key(session) == id { onLastDeleted(session) }
        case .reloaded:
            needsLastLookup = true
        case .changed, .deletedAll, .transcribing, .recoveredNotice, .notSaved:
            break
        }
        return current
    }

    /// Explicit deletion must win over an already suspended shelf read.
    func evictDeleted(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        revision &+= 1
        if let session = lastSession(), ids.contains(DictationHistory.key(session)) { onLastDeleted(session) }
        publish(rows.filter { !ids.contains($0.id) })
    }

    func refresh(revision current: UInt64) async {
        guard current == revision else { return }
        if needsLastLookup {
            if let session = lastSession(), let store {
                // A failed read does not tell us whether the row is gone.
                let missing = (try? await (store.dictationSummary(id: DictationHistory.key(session)) == nil)) == true
                guard current == revision else { return }
                if missing, lastSession() == session { onLastDeleted(session) }
            }
            needsLastLookup = false
        }
        let summaries = (try? await store?.dictationSummaries(before: nil, limit: Self.limit)) ?? []
        guard current == revision else { return }
        publish(summaries.map(Self.row))
    }

    private func publish(_ next: [NotchShelfRow]) {
        guard next != rows else { return }
        rows = next
        onRows(next)
    }

    // MARK: Mapping (D25)

    /// One shelf row; a dictation that is not done shows no words (its outcome is nil).
    static func row(_ summary: DictationSummary) -> NotchShelfRow {
        NotchShelfRow(
            id: summary.id, time: summary.createdAt.formatted(date: .omitted, time: .shortened),
            app: summary.appName, duration: Double(summary.audioMilliseconds ?? 0) / 1_000,
            preview: summary.preview, outcome: summary.state == .done ? outcome(summary.outcome) : nil,
            hasCopyText: summary.hasCopyText)
    }

    /// Every stored outcome code, one to one; nil stays nil.
    static func outcome(_ code: DictationOutcomeCode?) -> DictationItemOutcome? {
        switch code {
        case .inserted?: .inserted
        case .insertedUnverified?: .insertedUnverified
        case .copied?: .copied
        case .held?: .held
        case .cancelled?: .cancelled
        case .failed?: .failed
        case .recovered?: .recovered
        case nil: nil
        }
    }

    /// A stored raw value: one that does not decode (a code a later change adds) is nil, so it shows no words.
    static func outcome(raw: String?) -> DictationItemOutcome? {
        outcome(raw.flatMap(DictationOutcomeCode.init(rawValue:)))
    }
}
