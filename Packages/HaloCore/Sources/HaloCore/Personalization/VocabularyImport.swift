import Darwin
import Foundation

/// What an import file offers, before anything is written (add-personalization D15).
public struct ImportResult: Sendable, Equatable {
    public enum Row: Sendable, Equatable {
        case term(String)
        /// Write `right` when Halo hears `wrong` (Wispr's "Correct a misspelling" shape).
        case alias(wrong: String, right: String)
        case snippet(trigger: String, expansion: String)
    }

    public enum Skip: String, Sendable, CaseIterable {
        /// Already in the library, or earlier in the file.
        case duplicate
        /// Over 60 characters (term, alias or trigger) or 4,000 (expansion).
        case tooLong
        /// No text, or no letter or digit.
        case empty
        /// A snippet trigger that starts or ends with punctuation, like a typed Text Replacements shortcut
        /// (";email", "@thanks", "C++"). Halo matches spoken words, which drop that punctuation, so the trigger would
        /// fire on the bare word.
        case typedShortcut
    }

    public enum Refusal: Error, Sendable, Equatable {
        case tooLarge, unsupportedFormat

        public func message(for kind: VocabularyImport.Kind) -> String {
            switch (self, kind) {
            case (.tooLarge, _): "Halo imports files up to 3 MB."
            case (.unsupportedFormat, .dictionary): "Halo can import plain text, CSV or TSV files."
            case (.unsupportedFormat, .snippets):
                "Halo can import plain text, CSV or TSV files, and Text Replacements from System Settings."
            }
        }
    }

    /// The rows to add, in file order.
    public var rows: [Row] = []
    /// Rows skipped because the library already has them, for the caller to keep for good.
    public var known: [Row] = []
    /// Skipped rows by reason.
    public var skipped: [Skip: Int] = [:]
    /// Rows past the first `VocabularyImport.maximumRows`, left out.
    public var overLimit = 0
    /// Set when the whole file is refused; then there are no rows.
    public var refusal: Refusal?
    /// Dictionary rows that add a word the library and the earlier rows do not have; a "sounds like" row for a new
    /// word adds that word too.
    public var newWords = 0

    public var skippedCount: Int { skipped.values.reduce(0, +) }

    /// Dictionary rows that add a "sounds like" spelling.
    public var spellings: Int {
        rows.count(where: {
            if case .alias = $0 { true } else { false }
        })
    }
}

/// Parses dictionary and snippet imports: plain text, CSV (RFC 4180 quoting) or TSV, UTF-8 with or without a BOM or
/// UTF-16 with a BOM, and for snippets the Text Replacements property list from System Settings.
public enum VocabularyImport {
    public enum Kind: Sendable {
        case dictionary, snippets
    }

    /// How a text file's rows are split (D15).
    public enum Format: Sendable, Equatable {
        /// One dictionary entry per line, commas included; a line with a tab is two columns. Snippets need two
        /// columns, so a plain text snippet file is read as CSV.
        case plainText
        case csv
        case tsv

        /// `csv`, `tsv` or `tab` by the file's extension, any other extension plain text.
        public init(fileExtension: String) {
            switch fileExtension.lowercased() {
            case "csv": self = .csv
            case "tsv", "tab": self = .tsv
            default: self = .plainText
            }
        }
    }

    public static let maximumBytes = 3 * 1_024 * 1_024
    public static let maximumRows = 1_000
    public static let maximumTermLength = 60
    public static let maximumExpansionLength = 4_000

    static let dictionaryHeaders: Set<String> = ["word", "term", "phrase", "from", "wrong", "misspelling"]
    static let snippetHeaders: Set<String> = ["trigger", "shortcut", "snippet", "abbreviation"]

    /// Check the opened file's type and size, then read at most one byte past the limit to detect growth.
    public static func readFile(at url: URL) -> Result<Data, ImportResult.Refusal> {
        guard url.isFileURL else { return .failure(.unsupportedFormat) }
        let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            // A FIFO must not block while we check the opened file's type.
            return Darwin.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return .failure(.unsupportedFormat) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }

        var info = Darwin.stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            return .failure(.unsupportedFormat)
        }
        guard info.st_size <= maximumBytes else { return .failure(.tooLarge) }

        do {
            let readLimit = maximumBytes + 1
            var data = Data()
            while data.count < readLimit,
                let chunk = try file.read(upToCount: readLimit - data.count), !chunk.isEmpty
            {
                data.append(chunk)
            }
            guard data.count <= maximumBytes else { return .failure(.tooLarge) }
            return .success(data)
        } catch {
            return .failure(.unsupportedFormat)
        }
    }

    /// `existing` holds the library's keys (`TermFold.key` of entries and `aliasKey` of their spellings, or
    /// `SnippetFold.key` of triggers), so rows already there are skipped as duplicates. `format` comes from the file's
    /// extension; without one a file with a tab is TSV and any other CSV.
    public static func parse(data: Data, kind: Kind, existing: Set<String> = [], format: Format? = nil) -> ImportResult
    {
        guard data.count <= maximumBytes else { return ImportResult(refusal: .tooLarge) }
        let records: [[String]]
        if let plist = textReplacements(data) {
            guard kind == .snippets, let plist else { return ImportResult(refusal: .unsupportedFormat) }
            records = plist
        } else {
            guard let text = decode(data), !text.contains("\0") else {
                return ImportResult(refusal: .unsupportedFormat)
            }
            var table: [[String]]
            switch format {
            case .csv: table = parseDelimited(text, delimiter: ",")
            case .tsv: table = parseDelimited(text, delimiter: "\t")
            case .plainText where kind == .dictionary && !text.contains("\t"): table = lines(text)
            case .plainText, nil: table = parseDelimited(text, delimiter: text.contains("\t") ? "\t" : ",")
            }
            let headers = kind == .dictionary ? dictionaryHeaders : snippetHeaders
            if let first = table.first?.first, headers.contains(first.lowercased()) { table.removeFirst() }
            records = table
        }

        // The cap counts new rows only, so importing the same file again adds the rows the first import left out.
        var result = ImportResult()
        var seen = existing
        for record in records {
            switch row(record, kind: kind) {
            case .success(let row):
                guard seen.insert(key(of: row)).inserted else {
                    result.skipped[.duplicate, default: 0] += 1
                    if existing.contains(key(of: row)) { result.known.append(row) }
                    continue
                }
                if result.rows.count < maximumRows {
                    result.rows.append(row)
                    switch row {
                    case .term: result.newWords += 1
                    case .alias(_, let right): if seen.insert(TermFold.key(right)).inserted { result.newWords += 1 }
                    case .snippet: break
                    }
                } else {
                    result.overLimit += 1
                }
            case .failure(let skip):
                result.skipped[skip.reason, default: 0] += 1
            }
        }
        return result
    }

    // MARK: Rows

    private struct SkipError: Error {
        let reason: ImportResult.Skip
    }

    private static func row(_ cells: [String], kind: Kind) -> Result<ImportResult.Row, SkipError> {
        let first = cells.first ?? ""
        let second = cells.count > 1 ? cells[1] : ""
        switch kind {
        case .dictionary:
            if second.isEmpty { return term(first) }
            guard !first.isEmpty else { return .failure(SkipError(reason: .empty)) }
            guard first.count <= maximumTermLength, second.count <= maximumTermLength else {
                return .failure(SkipError(reason: .tooLong))
            }
            guard !TermFold.key(first).isEmpty, !TermFold.key(second).isEmpty else {
                return .failure(SkipError(reason: .empty))
            }
            if TermFold.key(first) == TermFold.key(second) { return term(second) }
            return .success(.alias(wrong: first, right: second))
        case .snippets:
            guard !first.isEmpty, !second.isEmpty, !SnippetFold.key(first).isEmpty else {
                return .failure(SkipError(reason: .empty))
            }
            guard first.count <= maximumTermLength, second.count <= maximumExpansionLength else {
                return .failure(SkipError(reason: .tooLong))
            }
            guard !SnippetFold.hasEdgePunctuation(first) else { return .failure(SkipError(reason: .typedShortcut)) }
            return .success(.snippet(trigger: first, expansion: second))
        }
    }

    private static func term(_ text: String) -> Result<ImportResult.Row, SkipError> {
        guard !text.isEmpty, !TermFold.key(text).isEmpty else { return .failure(SkipError(reason: .empty)) }
        guard text.count <= maximumTermLength else { return .failure(SkipError(reason: .tooLong)) }
        return .success(.term(text))
    }

    /// The duplicate key: a term's key, an alias's (wrong, right) keys, or a trigger's key.
    public static func key(of row: ImportResult.Row) -> String {
        switch row {
        case .term(let text): TermFold.key(text)
        case .alias(let wrong, let right): aliasKey(wrong: wrong, right: right)
        case .snippet(let trigger, _): SnippetFold.key(trigger)
        }
    }

    /// The duplicate key of a "sounds like" spelling `wrong` of the word `right`, for `parse`'s `existing`.
    public static func aliasKey(wrong: String, right: String) -> String {
        "\(TermFold.key(wrong))\u{1F}\(TermFold.key(right))"
    }

    // MARK: Formats

    /// UTF-16 with a BOM, or UTF-8 with or without one; nil when the bytes are not text.
    private static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(3))
        if bytes.starts(with: [0xFF, 0xFE]) { return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) }
        if bytes.starts(with: [0xFE, 0xFF]) { return String(data: data.dropFirst(2), encoding: .utf16BigEndian) }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        return String(data: data, encoding: .utf8)
    }

    /// The Text Replacements list ("Text Substitutions.plist": dictionaries with `shortcut` and `phrase`) as
    /// (trigger, expansion) records. Nil when the data is not a property list; `.some(nil)` when it is one in another
    /// shape.
    private static func textReplacements(_ data: Data) -> [[String]]?? {
        let head = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            head.hasPrefix("bplist00") || head.hasPrefix("<?xml") || head.hasPrefix("<!DOCTYPE plist")
                || head.hasPrefix("<plist")
        else { return nil }
        guard let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]]
        else { return .some(nil) }
        return list.map { item in
            [
                (item["shortcut"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                (item["phrase"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            ]
        }
    }

    /// One single-cell record per non-blank line, trimmed.
    static func lines(_ text: String) -> [[String]] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { [$0] }
    }

    /// RFC 4180 records: quoted fields may hold the delimiter, line breaks and doubled quotes; cells are trimmed and
    /// blank lines dropped.
    static func parseDelimited(_ text: String, delimiter: Character) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var index = text.startIndex
        func endField() {
            record.append(field.trimmingCharacters(in: .whitespaces))
            field = ""
        }
        func endRecord() {
            endField()
            if record.contains(where: { !$0.isEmpty }) { records.append(record) }
            record = []
        }
        while index < text.endIndex {
            let character = text[index]
            index = text.index(after: index)
            if quoted {
                if character == "\"" {
                    if index < text.endIndex, text[index] == "\"" {
                        field.append("\"")
                        index = text.index(after: index)
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"", field.allSatisfy(\.isWhitespace) {
                field = ""
                quoted = true
            } else if character == delimiter {
                endField()
            } else if character.isNewline {
                endRecord()
            } else {
                field.append(character)
            }
        }
        endRecord()
        return records
    }
}
