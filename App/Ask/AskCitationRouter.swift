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
    private let session: AskSession
    private weak var dictations: DictationsModel?
    private let openDictation: (String) -> Void

    init(
        session: AskSession, dictations: DictationsModel?, presenter: AskCitationPresenter = AskCitationPresenter(),
        openDictation: @escaping (String) -> Void
    ) {
        self.session = session
        self.dictations = dictations
        self.presenter = presenter
        self.openDictation = openDictation
    }

    func show(
        _ record: AskSourceRecord, source: AskSourceInput, anchor: NSView, isCurrent: @escaping @MainActor () -> Bool
    ) {
        guard record.kind == ItemKind.dictation.rawValue, isCurrent() else { return }
        lookup?.cancel()
        if record.excerptRemoved {
            presenter.show(.deleted(number: source.id), at: anchor, play: {}, openInHalo: {})
            return
        }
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

    func close() {
        lookup?.cancel()
        presenter.close()
    }
}
