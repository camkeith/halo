import Foundation
import HaloData
import HaloNotes
import NaturalLanguage

/// Matches text on the existing background worker, off the store, and stops soon after a dictation starts.
struct GraphMentionAdapter: GraphNoteMentionIndexing, GraphMeetingMentionIndexing {
    /// Finds names nobody added yet. Tests pass their own, so they do not depend on the system's language data.
    var detect: @Sendable (String) -> [GraphDetectedName] = Self.systemNames

    func matches(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    {
        guard mayProceed() else { throw CancellationError() }
        guard !snapshot.names.isEmpty else { return [] }
        let document = HaloMarkdown.parse(snapshot.body)
        let metadata = Self.metadata(document)
        return try matches(names: snapshot.names, mayProceed: mayProceed) { name, options in
            MentionFinder.mentions(of: [name], in: snapshot.body, document: document, options: options)
                .filter { range in !metadata.contains { NSIntersectionRange($0, range).length > 0 } }
        }
    }

    func matches(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphNoteMentionMatch]
    {
        try matches(names: snapshot.names, mayProceed: mayProceed) { name, options in
            MentionFinder.literalMentions(of: [name], in: snapshot.text, options: options)
        }
    }

    func detectedNames(in snapshot: GraphNoteMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    {
        guard mayProceed() else { throw CancellationError() }
        let document = HaloMarkdown.parse(snapshot.body)
        let skipped = Self.metadata(document) + MentionFinder.excludedRanges(document)
        return try detect(inPiecesOf: snapshot.body, mayProceed: mayProceed).filter { name in
            !skipped.contains { NSIntersectionRange($0, NSRange(name.range)).length > 0 }
        }
    }

    func detectedNames(in snapshot: GraphMeetingMentionSnapshot, mayProceed: @Sendable () -> Bool) throws
        -> [GraphDetectedName]
    {
        try detect(inPiecesOf: snapshot.text, mayProceed: mayProceed)
    }

    /// Whole lines, about 16,000 characters at a time, asking before each piece. No name crosses a line.
    private func detect(inPiecesOf text: String, mayProceed: @Sendable () -> Bool) throws -> [GraphDetectedName] {
        var names: [GraphDetectedName] = []
        var start = text.startIndex
        var offset = 0
        while start < text.endIndex {
            guard mayProceed() else { throw CancellationError() }
            let target = text.utf16.index(start, offsetBy: 16_000, limitedBy: text.endIndex) ?? text.endIndex
            let end = text[target...].firstIndex(where: \.isNewline).map(text.index(after:)) ?? text.endIndex
            let piece = String(text[start..<end])
            for name in detect(piece) {
                names.append(
                    .init(kind: name.kind, range: name.range.lowerBound + offset..<name.range.upperBound + offset))
            }
            offset += piece.utf16.count
            start = end
        }
        return names
    }

    private static func metadata(_ document: NoteDocument) -> [NSRange] {
        document.blocks.compactMap { block in block.kind == .html ? block.range : block.blockIDRange }
            + document.spans.filter { $0.kind == .html }.map(\.range)
            + document.footnoteReferences.map(\.range)
            + document.footnotes.map {
                NSRange(location: $0.range.location, length: $0.textRange.location - $0.range.location)
            }
    }

    /// macOS finds the names on this Mac. A result is only ever a suggestion.
    static func systemNames(in text: String) -> [GraphDetectedName] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names: [GraphDetectedName] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]
        ) { tag, range in
            let name = text[range]
            let kind: GraphOwnerIdentity.Kind
            switch tag {
            case .personalName: kind = .person
            case .organizationName: kind = .company
            default: return true
            }
            let words = name.split(whereSeparator: \.isWhitespace)
            if name.first?.isUppercase == true, name.count > 1, (1...5).contains(words.count),
                !name.contains(where: { $0.isNewline || $0.isNumber })
            {
                let found = NSRange(range, in: text)
                names.append(.init(kind: kind, range: found.location..<NSMaxRange(found)))
            }
            return true
        }
        return names
    }

    private func matches(
        names: [GraphMentionName], mayProceed: @Sendable () -> Bool,
        ranges: (String, String.CompareOptions) -> [NSRange]
    ) throws -> [GraphNoteMentionMatch] {
        var matches: [GraphNoteMentionMatch] = []
        for name in names {
            guard mayProceed() else { throw CancellationError() }
            for range in ranges(name.spelling, name.matchesCase ? [] : [.caseInsensitive, .diacriticInsensitive]) {
                guard mayProceed() else { throw CancellationError() }
                matches.append(.init(personID: name.ownerID, range: range.location..<NSMaxRange(range)))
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
