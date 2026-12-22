import Foundation
import HaloCore
import HaloData
import HaloPlatform

/// What dictation copies at key-down (add-personalization D3, D14): the glossary `PersonalizationStore` last
/// published, with the common-word answers for its own term words looked up here, on the main actor, so no dictation
/// pays for them (D5); and the snippets. It also carries the dictation's personalization back to the store: pairs
/// learned in the same field (D12) and, after a dictation settles, the replacements whose use is counted.
@MainActor final class PersonalizationSnapshot {
    private(set) var glossary = AppGlossary.empty
    private(set) var snippets = SnippetSet.empty
    /// Set once the library is open; until then dictation runs with an empty dictionary and nothing is recorded.
    var store: PersonalizationStore?
    /// Dictation history, which says whether it keeps a dictation as it begins (add-small-requests D2).
    var history: DictationHistory?
    private let commonWords: SpellCheckerCommonWords
    private let language: @MainActor () -> DictationLanguage
    /// Each transcribed session's replacements, until it settles.
    private var pending: [UUID: [LoggedReplacement]] = [:]
    /// Sessions that began while history was off or the library closed: no row of theirs can be deleted later.
    private var notKept: Set<UUID> = []

    init(commonWords: SpellCheckerCommonWords, language: @escaping @MainActor () -> DictationLanguage) {
        self.commonWords = commonWords
        self.language = language
    }

    /// The store's setter: keeps the glossary with the answers for every word of its terms, looked up a spell checker
    /// call's worth at a time.
    func publish(_ published: PersonalizationStore.Published) {
        let words = Array(
            published.glossary.entries.reduce(into: Set<String>()) {
                $0.formUnion(SnapPass.lookupWords($1.canonical))
            })
        var answers = CommonWords()
        var start = 0
        while start < words.count {
            let end = min(words.count, start + SpellCheckerCommonWords.lookupLimit)
            answers = answers.merging(commonWords.answers(for: words[start..<end], language: language()))
            start = end
        }
        glossary = AppGlossary(glossary: published.glossary, termWords: answers)
        snippets = published.snippets
    }

    /// The controller's `learned` dependency (D12). History applies what it has queued first, so a dictation that
    /// just ended is in the library or its journal before the store looks for it.
    @discardableResult func learned(_ pairs: [LearnedPair], from session: UUID) -> Task<Void, Never>? {
        guard let store else { return nil }
        let origin = origin(of: session)
        return Task { [history] in
            await history?.flush()
            await store.learnedInField(pairs, from: origin)
        }
    }

    /// `CleanupSettings.onStyleSigns` (add-writing-styles-and-languages D8): what the owner made of the style of
    /// `session`'s text, stored like the pairs above.
    @discardableResult func styleSigns(
        _ signs: [StyleSign], kind: WritingKind, from session: UUID
    ) -> Task<Void, Never>? {
        guard let store else { return nil }
        let origin = origin(of: session)
        return Task { [history] in
            await history?.flush()
            await store.styleSigns(signs, kind: kind, source: .field, from: origin)
        }
    }

    private func origin(of session: UUID) -> LearnedOrigin {
        notKept.contains(session) ? .notKept : .dictation(DictationHistory.key(session))
    }

    /// Wraps dictation history's sink so a settled dictation's replacements are counted as uses (D3), whether or
    /// not history keeps the dictation. A cancelled or discarded dictation counts nothing.
    func sink(wrapping history: DictationHistorySink) -> DictationHistorySink {
        var sink = history
        sink.began = { [weak self] start in
            if let self, self.history?.isKeeping != true { self.notKept.insert(start.id) }
            history.began(start)
        }
        sink.transcribed = { [weak self] id, text in
            if !text.replacements.isEmpty { self?.pending[id] = text.replacements }
            history.transcribed(id, text)
        }
        sink.settledWithFieldGroup = { [weak self] id, outcome, group in
            history.settledWithFieldGroup(id, outcome, group)
            guard let self, let replacements = self.pending.removeValue(forKey: id) else { return }
            switch outcome {
            case .cancelled, .discarded, .command: return
            case .inserted, .failed: break
            }
            guard let store = self.store else { return }
            Task { await store.recordUses(replacements) }
        }
        return sink
    }
}
