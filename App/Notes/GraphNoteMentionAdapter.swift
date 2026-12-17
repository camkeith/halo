import Foundation
import HaloData
import HaloNotes

/// The markdown parse runs on the existing background worker, outside the note save transaction.
struct GraphNoteMentionAdapter: GraphNoteMentionIndexing {
    func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    {
        guard mayProceed() else { throw CancellationError() }
        guard !snapshot.people.isEmpty else { return [] }
        let document = HaloMarkdown.parse(snapshot.body)
        let metadata =
            document.blocks.compactMap { block in block.kind == .html ? block.range : block.blockIDRange }
            + document.spans.filter { $0.kind == .html }.map(\.range)
            + document.footnoteReferences.map(\.range)
            + document.footnotes.map {
                NSRange(location: $0.range.location, length: $0.textRange.location - $0.range.location)
            }
        var matches: [GraphNoteMentionMatch] = []
        for person in snapshot.people {
            guard mayProceed() else { throw CancellationError() }
            let ranges = MentionFinder.mentions(
                of: [person.displayName], in: snapshot.body, document: document,
                options: [.caseInsensitive, .diacriticInsensitive])
            for range in ranges where !metadata.contains(where: { NSIntersectionRange($0, range).length > 0 }) {
                guard mayProceed() else { throw CancellationError() }
                matches.append(.init(personID: person.id, range: range.location..<NSMaxRange(range)))
            }
        }
        matches.sort { ($0.range.lowerBound, -$0.range.count) < ($1.range.lowerBound, -$1.range.count) }
        var nonoverlapping: [GraphNoteMentionMatch] = []
        for match in matches where nonoverlapping.last.map({ $0.range.upperBound <= match.range.lowerBound }) ?? true {
            nonoverlapping.append(match)
        }
        return nonoverlapping
    }
}
