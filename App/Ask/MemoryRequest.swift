import Foundation
import HaloCore
import HaloData
import HaloUI

/// Remember… on words that the owner chose, or Edit… on a card (add-agent-memory D4). The sheet opens with them.
struct MemoryRequest {
    enum Source {
        case message(AskVersion, Range<Int>)
        case item(MemoryItem)
        /// New Memory: the owner writes it.
        case typed
    }

    let input: AskInput
    let source: Source
    let kind: MemoryKind

    static let new = MemoryRequest()

    private init() {
        input = AskInput("")
        source = .typed
        kind = .fact
    }

    /// Words from a note, a dictation or a transcript line. They can only become a fact.
    init(_ words: String, in item: MemoryItem) {
        // A picture in a note's reading view is one such character.
        let words = words.replacing("\u{FFFC}", with: "")
        // In the sheet, these marks only say that the owner brought nothing in from outside. The store reads the item's own
        // trust label, and whether the item says the words.
        input = AskInput(words, origins: [AskInputSpan(0..<words.utf16.count, .typed)])
        source = .item(item)
        kind = .fact
    }

    init(_ version: AskVersion, _ range: Range<Int>? = nil, kind: MemoryKind = .fact) {
        let range = range ?? 0..<version.text.utf16.count
        input = AskInput(
            AskMemory.words(range, in: version),
            origins: version.origins.part(range))
        source = .message(version, range)
        self.kind = kind
    }

    var caption: String {
        switch (source, kind) {
        case (.item, _): "Halo keeps this as a fact, and forgets it when you delete where it came from."
        case (.typed, _): "One sentence. Halo keeps it on this Mac and can use it in Ask."
        case (.message, .fact): "Halo keeps this as a fact."
        case (.message, .preference): "Halo keeps this as how it answers."
        }
    }

    /// Why the sheet asks, for the words as the owner has them now (D2). Words from an item are never the owner's own.
    func why(_ input: AskInput) -> String? {
        if case .item = source { return Self.why(input, isOwnSource: false) }
        return Self.why(input, isOwnSource: true)
    }

    /// The same for Edit, where `isOwnSource` says whether the old words were the owner's own.
    static func why(_ input: AskInput, isOwnSource: Bool) -> String? {
        let words = input.trimmed
        let isOwn = isOwnSource && words.origins.areOwn(in: 0..<words.text.utf16.count)
        return MemoryRefusal.caution(words.text, isOwn: isOwn).map(AskMemory.why)
    }

    func save(_ edited: AskInput, as kind: MemoryKind? = nil, in store: LocalStore) async throws -> MemorySaveResult {
        let trimmed = edited.trimmed
        // A part of the words is that part, with its own marks. Anything else was changed in the sheet.
        let part = Range((input.text as NSString).range(of: trimmed.text, options: .literal))
        let origin: MemoryOrigin
        switch source {
        case .typed: origin = .typed(trimmed.origins)
        case .item(let item): origin = .taken(item, edited: part == nil ? trimmed.origins : nil)
        case .message(let version, let range):
            origin = .asked(
                versionID: version.id,
                range: part.map { range.lowerBound + $0.lowerBound..<range.lowerBound + $0.upperBound } ?? range,
                edited: part == nil ? trimmed.origins : nil)
        }
        return try await store.saveMemory(
            trimmed.text, kind: kind ?? self.kind, from: origin, confirmed: true, at: .now)
    }
}

extension AskInput {
    /// Without the space around the words, and with the marks of what is left.
    var trimmed: AskInput {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = (text as NSString).range(of: words).location
        guard !words.isEmpty, start != NSNotFound else { return AskInput("") }
        return AskInput(words, origins: origins.part(start..<start + words.utf16.count))
    }
}
