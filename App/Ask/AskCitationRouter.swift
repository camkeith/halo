import AppKit
import HaloCore
import HaloData
import HaloUI

/// Opens a cited dictation's popover for either Ask host (D18): the saved excerpt, Play when the dictation's audio
/// is still kept (replayed in memory through the Dictations player), Open in Halo, or the deleted state. Every action
/// rechecks that the source still exists and that the reply is still the one on screen.
@MainActor final class AskCitationRouter {
    let presenter: AskCitationPresenter
    private var lookup: Task<Void, Never>?
    private var erasedWords: Task<Void, Never>?
    private let session: AskSession
    private weak var dictations: DictationsModel?
    private let openDictation: (String) -> Void
    private let openIndexed: ((ItemKind, String, Int) -> Void)?

    init(
        session: AskSession, dictations: DictationsModel?, presenter: AskCitationPresenter = AskCitationPresenter(),
        openIndexed: ((ItemKind, String, Int) -> Void)? = nil,
        openDictation: @escaping (String) -> Void
    ) {
        self.session = session
        self.dictations = dictations
        self.presenter = presenter
        self.openDictation = openDictation
        self.openIndexed = openIndexed
        // An open card closes: it can quote what was just forgotten, and it reads the library when it opens again.
        erasedWords = Task { [weak self, store = session.store] in
            await followErasedWords(in: store) { self?.close() }
        }
    }

    isolated deinit { erasedWords?.cancel() }

    func show(
        _ record: AskSourceRecord, source: AskSourceInput, replyID: String?, anchor: NSView,
        isCurrent: @escaping @MainActor () -> Bool
    ) {
        if record.kind == "memory" {
            return showMemory(record, source: source, anchor: anchor, isCurrent: isCurrent)
        }
        guard let kind = ItemKind(rawValue: record.kind), isCurrent(), kind != .chat else { return }
        lookup?.cancel()
        if record.excerptRemoved {
            presenter.show(.deleted(number: source.id), at: anchor, play: {}, openInHalo: {})
            return
        }
        if kind == .note || kind == .meeting {
            guard let replyID, openIndexed != nil else { return }
            lookup = Task { [weak self, weak anchor] in
                guard let self, let bound = try? await session.indexedCitation(replyID: replyID, number: record.number),
                    bound.source.itemID == record.itemID, bound.source.kind == record.kind,
                    let quote = bound.source.excerpt, let anchor, !Task.isCancelled, isCurrent(),
                    anchor.window != nil, anchor.accessibilityLabel() == source.label
                else { return }
                presenter.show(
                    .available(source: source, words: .init(cited: quote), recordingDuration: nil),
                    at: anchor, play: {},
                    openInHalo: { [weak self] in
                        Task {
                            guard let self, isCurrent(),
                                let fresh = try? await self.session.indexedCitation(
                                    replyID: replyID, number: record.number),
                                fresh.source.itemID == record.itemID, fresh.source.kind == record.kind,
                                isCurrent()
                            else { return }
                            self.openIndexed?(kind, replyID, record.number)
                        }
                    })
            }
            return
        }
        guard kind == .dictation else { return }
        lookup = Task { [weak self, weak anchor] in
            // The lookup holds the session only while it runs; the popover's actions below hold it weakly.
            guard let session = self?.session else { return }
            let dictation: DictationRecord?
            do {
                dictation = try await session.dictationSource(record.itemID)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, isCurrent(), let anchor, anchor.window != nil,
                anchor.accessibilityLabel() == source.label
            else { return }
            guard let dictation else {
                presenter.show(.deleted(number: source.id), at: anchor, play: {}, openInHalo: {})
                return
            }
            let duration =
                dictations != nil && dictation.hasAudio && !dictation.audioUnreadable
                ? dictation.audioMilliseconds.map { AskTimeFormat.clock(Double($0) / 1_000) } : nil
            let openDictation = self.openDictation
            presenter.show(
                .available(source: source, words: .init(cited: source.excerpt), recordingDuration: duration),
                at: anchor,
                play: { [weak dictations = self.dictations, weak session] in
                    Task {
                        guard let latest = try? await session?.dictationSource(record.itemID),
                            latest.hasAudio, !latest.audioUnreadable, isCurrent()
                        else { return }
                        await dictations?.play(id: record.itemID)
                    }
                },
                openInHalo: { [weak session] in
                    Task {
                        guard (try? await session?.dictationSource(record.itemID)) != nil, isCurrent() else { return }
                        openDictation(record.itemID)
                    }
                })
        }
    }

    /// A cited memory: the sentence, how and when Halo learned it, and Open in Halo (add-agent-memory D5).
    private func showMemory(
        _ record: AskSourceRecord, source: AskSourceInput, anchor: NSView, isCurrent: @escaping @MainActor () -> Bool
    ) {
        guard isCurrent() else { return }
        lookup?.cancel()
        lookup = Task { [weak self, weak anchor] in
            guard let session = self?.session else { return }
            let memory = record.excerptRemoved ? nil : try? await session.memory(version: record.itemID)
            guard let self, !Task.isCancelled, isCurrent(), let anchor, anchor.window != nil else { return }
            guard let memory else {
                return presenter.show(.deleted(number: source.id), at: anchor, play: {}, openInHalo: {})
            }
            presenter.show(
                .available(source: source, words: .init(cited: memory.words), recordingDuration: nil), at: anchor,
                play: {}, openInHalo: { [weak session] in session?.openMemory?(memory.memoryID) })
        }
    }

    func close() {
        lookup?.cancel()
        presenter.close()
    }
}
