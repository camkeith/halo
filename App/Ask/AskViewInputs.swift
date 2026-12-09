import AppKit
import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Map stored values into the package's presentation inputs without giving HaloUI access to the library.
enum AskViewInputs {
    static func draftCard(_ item: AskSession.DraftFile) -> AskCardInput {
        let draft = item.file.draft
        return card(
            id: item.id, name: item.file.reference.name, kind: draft.kind, pages: draft.pageCount,
            lines: draft.lineCount, thumbnail: draft.thumbnail)
    }

    private static func card(
        id: String, name: String, kind: String, pages: Int?, lines: Int?, thumbnail: Data?
    ) -> AskCardInput {
        let type: String
        switch kind {
        case "pdf": type = "PDF"
        case "image": type = "Image"
        case "markdown": type = "Markdown"
        case "rtf": type = "Rich text"
        case "text": type = "Text"
        default: type = "File"
        }
        let detail =
            pages.map { "\($0) \($0 == 1 ? "page" : "pages")" }
            ?? lines.map { "\($0) \($0 == 1 ? "line" : "lines")" }
        return AskCardInput(
            id: id, kind: kind == "image" ? .image : .file, name: name, typeName: type, detail: detail,
            unreadable: kind == "file", symbol: kind == "image" ? "photo" : "doc",
            thumbnail: thumbnail.flatMap(NSImage.init(data:)))
    }

    static func lookIn(_ scope: AskScope) -> AskComposerState.LookIn {
        let all = LookInRowInput(id: "everything", label: "Everything", checked: scope.isEverything)
        let kinds = scope.shipped.map {
            LookInRowInput(id: $0.rawValue, label: $0.title, checked: scope.kinds.contains($0))
        }
        return .init(
            label: scope.label, symbol: "line.3.horizontal.decrease", narrowed: !scope.isEverything,
            menu: .init(sections: [[all], kinds]))
    }

    static func message(_ transcript: AskSession.Transcript, version: AskVersion, now: Date) -> AskMessageInput {
        let cards = version.attachments.enumerated().compactMap { index, ref in
            transcript.blobs[ref.blobHash].map { blob in
                card(
                    id: String(index), name: ref.name, kind: blob.kind, pages: blob.pageCount,
                    lines: blob.lineCount, thumbnail: blob.thumbnail)
            }
        }
        let format = AskTimeFormat()
        return AskMessageInput(
            text: version.text, cards: cards, lookIn: lookIn(version.lookIn),
            time: format.time(version.sentAt, now: now), sentTooltip: format.sentTooltip(version.sentAt))
    }

    static func rows(
        _ transcript: AskSession.Transcript, preview: AskRunner.Preview?, appearance: AskAppearance
    ) -> [AskThreadRow] {
        let versions = transcript.thread.selectedPath()
        let format = AskTimeFormat()
        let now = Date.now
        return versions.flatMap { version -> [AskThreadRow] in
            let message = message(transcript, version: version, now: now)
            let owner = AskThreadRow(turn: version.turnID, version: version.id, side: .owner, label: "You") {
                AskMessageRow(
                    message: message, canSend: false, appearance: appearance, cards: AskCardActions(),
                    toggleLookIn: { _ in nil }, perform: { _ in })
            }
            let reply = version.reply
            let details = transcript.replies[version.id]
            let live = reply?.state.isFinal == true || preview?.versionID != version.id ? nil : preview
            guard reply != nil || live?.evidenceLine != nil else { return [owner] }
            let text = live?.text ?? reply?.text ?? ""
            let records = live?.sources ?? details?.sources ?? []
            let citations = AskCitations(text, passages: Set(records.map(\.number)))
            // The prompt's numbers label evidence until a citation appears. Then show only the cited cards,
            // in first-use order, so an uncited passage cannot share a displayed number with a citation.
            let shown =
                citations.cited.isEmpty
                ? records
                : citations.cited.compactMap { number in
                    records.first { $0.number == number }
                }
            let sources = shown.enumerated().map { index, record in
                source(record, number: citations.cited.isEmpty ? record.number : index + 1, format: format, now: now)
            }
            let evidence =
                live?.evidenceLine
                ?? details?.evidence.map {
                    AskPassages.evidenceLine(
                        kinds: $0.kinds.compactMap(AskScope.Kind.init(rawValue:)), passages: $0.passages,
                        items: $0.items)
                }
            let date = reply?.finishedAt ?? reply?.startedAt ?? version.sentAt
            let result: AskReplyResult
            switch reply?.state {
            case .searchOnly: result = .searchOnly
            case .stopped: result = .stopped
            case .done: result = reply?.modelID.map { .generated(model: $0, mode: "Ask") } ?? .stopped
            case .failed: result = .failed("Ask couldn’t show this reply.")
            default: result = .working
            }
            let blocks = AskMarkdown.blocks(text, final: result != .working)
            let line = evidence ?? (result == .working ? "Looking in your library…" : "Worked for")
            let input = AskReplyInput(
                versionID: version.id,
                completed: blocks.completed.map { block($0, citations: citations) },
                open: blocks.open.map { block($0, citations: citations) }, sources: sources, result: result,
                workLine: line, evidence: [], time: format.time(date, now: now),
                timeTooltip: format.finishedTooltip(date, took: Double(details?.durationMilliseconds ?? 0) / 1000),
                spokenText: "Halo", spokenValue: text.isEmpty ? line : text, last: version.id == versions.last?.id,
                readAloudAvailable: false)
            let answer = AskThreadRow(
                turn: version.turnID, version: version.id, side: .reply, label: "Halo", finished: result != .working
            ) {
                AskReplyView(
                    reply: input, appearance: appearance, recover: { _ in }, perform: { _ in },
                    selectVersion: { _ in }, citation: { _, _ in })
            }
            return [owner, answer]
        }
    }

    private static func block(_ value: AskMarkdown.Block, citations: AskCitations) -> AskBlockInput {
        func runs(_ text: String) -> [AskRunInput] {
            citations.runs(for: text).map {
                switch $0 {
                case .text(let text): .text(text)
                case .anchor(let number, _): .anchor(number)
                }
            }
        }
        switch value {
        case .paragraph(let text): return .paragraph(runs(text))
        case .bullet(let text): return .bullet(runs(text))
        case .numbered(let number, let text): return .numbered(number, runs(text))
        case .code(_, let text): return .code(text)
        }
    }

    private static func source(
        _ source: AskSourceRecord, number: Int, format: AskTimeFormat, now: Date
    ) -> AskSourceInput {
        let kind = ItemKind(rawValue: source.kind)
        return AskSourceInput(
            id: number, sourceID: "\(source.number):\(source.itemID)",
            title: source.excerptRemoved ? "This source was deleted." : (source.title ?? kind?.title ?? "Source"),
            symbol: kind?.section.systemImage ?? "doc.text",
            time: source.itemDate.map { format.time($0, now: now) } ?? "",
            excerpt: source.excerpt ?? "")
    }
}
