import HaloCore
import HaloData
import HaloUI
import SwiftUI

/// Map stored values into the package's presentation inputs without giving HaloUI access to the library.
enum AskViewInputs {
    static func lookIn(_ scope: AskScope) -> AskComposerState.LookIn {
        let all = LookInRowInput(id: "everything", label: "Everything", checked: scope.isEverything)
        let kinds = scope.shipped.map {
            LookInRowInput(id: $0.rawValue, label: $0.title, checked: scope.kinds.contains($0))
        }
        return .init(
            label: scope.label, symbol: "line.3.horizontal.decrease", narrowed: !scope.isEverything,
            menu: .init(sections: [[all], kinds]))
    }

    static func rows(_ transcript: AskSession.Transcript, appearance: AskAppearance) -> [AskThreadRow] {
        let versions = transcript.thread.selectedPath()
        let format = AskTimeFormat()
        let now = Date.now
        return versions.flatMap { version -> [AskThreadRow] in
            let message = AskMessageInput(
                text: version.text, cards: [], lookIn: lookIn(version.lookIn),
                time: format.time(version.sentAt, now: now), sentTooltip: format.sentTooltip(version.sentAt))
            let owner = AskThreadRow(turn: version.turnID, version: version.id, side: .owner, label: "You") {
                AskMessageRow(
                    message: message, canSend: false, appearance: appearance, cards: AskCardActions(),
                    toggleLookIn: { _ in nil }, perform: { _ in })
            }
            guard let reply = version.reply, let details = transcript.replies[version.id] else { return [owner] }
            let sources = details.sources.map { source($0, format: format, now: now) }
            let evidence = details.evidence.map {
                AskPassages.evidenceLine(
                    kinds: $0.kinds.compactMap(AskScope.Kind.init(rawValue:)), passages: $0.passages, items: $0.items)
            }
            let date = reply.finishedAt ?? reply.startedAt
            let line = reply.state == .searchOnly ? evidence ?? "Searched on this Mac" : "Ask couldn’t show this reply."
            let input = AskReplyInput(
                versionID: version.id,
                completed: reply.text.isEmpty ? [] : [.paragraph([.text(reply.text)])], open: nil, sources: sources,
                result: reply.state == .searchOnly ? .searchOnly : .stopped,
                workLine: line, evidence: [], time: format.time(date, now: now),
                timeTooltip: format.finishedTooltip(date, took: Double(details.durationMilliseconds ?? 0) / 1000),
                spokenText: "Halo", spokenValue: line, last: version.id == versions.last?.id,
                readAloudAvailable: false)
            let answer = AskThreadRow(
                turn: version.turnID, version: version.id, side: .reply, label: "Halo", finished: true
            ) {
                AskReplyView(
                    reply: input, appearance: appearance, recover: { _ in }, perform: { _ in },
                    selectVersion: { _ in }, citation: { _, _ in })
            }
            return [owner, answer]
        }
    }

    private static func source(_ source: AskSourceRecord, format: AskTimeFormat, now: Date) -> AskSourceInput {
        let kind = ItemKind(rawValue: source.kind)
        return AskSourceInput(
            id: source.number, sourceID: "\(source.number):\(source.itemID)",
            title: source.excerptRemoved ? "This source was deleted." : (source.title ?? kind?.title ?? "Source"),
            symbol: kind?.section.systemImage ?? "doc.text",
            time: source.itemDate.map { format.time($0, now: now) } ?? "",
            excerpt: source.excerpt ?? "")
    }
}
