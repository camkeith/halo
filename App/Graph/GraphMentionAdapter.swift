import Foundation
import HaloData
import HaloNotes

/// Matches text on the existing background worker, outside the source write transaction.
struct GraphMentionAdapter: GraphNoteMentionIndexing, GraphMeetingMentionIndexing {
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
        return try matches(people: snapshot.people, mayProceed: mayProceed) { name in
            MentionFinder.mentions(
                of: [name], in: snapshot.body, document: document, options: [.caseInsensitive, .diacriticInsensitive]
            ).filter { range in !metadata.contains { NSIntersectionRange($0, range).length > 0 } }
        }
    }

    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    {
        try matches(people: snapshot.people, mayProceed: mayProceed) { name in
            MentionFinder.literalMentions(
                of: [name], in: snapshot.text, options: [.caseInsensitive, .diacriticInsensitive])
        }
    }

    private func matches(
        people: [GraphOwnerIdentity], mayProceed: @Sendable () -> Bool, ranges: (String) -> [NSRange]
    ) throws -> [GraphNoteMentionMatch] {
        var matches: [GraphNoteMentionMatch] = []
        for person in people {
            guard mayProceed() else { throw CancellationError() }
            for range in ranges(person.displayName) {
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
