import Foundation
import HaloCore
import Testing

@Suite struct VocabularyImportTests {
    /// The library's own rows are reported, so the caller can keep them; a row repeated in the file is only skipped.
    @Test func rowsTheLibraryHasAreReported() {
        let existing: Set = [TermFold.key("Szaphir"), VocabularyImport.aliasKey(wrong: "Safeer", right: "Szaphir")]
        let result = parse("szaphir\nSafeer,Szaphir\npgvector\npgvector", existing: existing)
        #expect(result.known == [.term("szaphir"), .alias(wrong: "Safeer", right: "Szaphir")])
        #expect(result.rows == [.term("pgvector")])
        #expect(result.skipped == [.duplicate: 3])
    }

    private func parse(_ text: String, _ kind: VocabularyImport.Kind = .dictionary, existing: Set<String> = [])
        -> ImportResult
    {
        VocabularyImport.parse(data: Data(text.utf8), kind: kind, existing: existing)
    }

    @Test func headerAndDuplicatesOfExistingKeys() {
        let words = (0..<120).map { "Word" + letterCode($0, width: 2) }
        let existing = Set(words.prefix(3).map(TermFold.key))
        let result = parse((["word"] + words).joined(separator: "\n") + "\n", existing: existing)
        #expect(result.rows.count == 117)
        #expect(result.skipped == [.duplicate: 3])
        #expect(result.rows.first == .term("Wordad"))
        #expect(result.refusal == nil)
    }

    @Test func twoColumnsAreAnAlias() {
        let result = parse("c thirty,calendly.com/call/30-mins\n")
        #expect(result.rows == [.alias(wrong: "c thirty", right: "calendly.com/call/30-mins")])
    }

    @Test func quotedCSV() {
        let result = parse("term\n\"Smith, Jones\"\n\"two\nlines\"\n\"say \"\"hi\"\"\",Hi\n")
        #expect(result.rows == [.term("Smith, Jones"), .term("two\nlines"), .alias(wrong: "say \"hi\"", right: "Hi")])
    }

    @Test func tsv() {
        let result = parse("from\tto\nsequel\tSQL\npgvector\t\n")
        #expect(result.rows == [.alias(wrong: "sequel", right: "SQL"), .term("pgvector")])
    }

    @Test func utf16WithBOM() {
        var data = Data([0xFF, 0xFE])
        data.append("Szaphir\nJoaquín\n".data(using: .utf16LittleEndian)!)
        let result = VocabularyImport.parse(data: data, kind: .dictionary)
        #expect(result.rows == [.term("Szaphir"), .term("Joaquín")])
        var bigEndian = Data([0xFE, 0xFF])
        bigEndian.append("Eoin\n".data(using: .utf16BigEndian)!)
        #expect(VocabularyImport.parse(data: bigEndian, kind: .dictionary).rows == [.term("Eoin")])
        let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data("Aoife\n".utf8)
        #expect(VocabularyImport.parse(data: utf8BOM, kind: .dictionary).rows == [.term("Aoife")])
    }

    @Test func cjkRowsAreBothAdded() {
        #expect(parse("張偉\n王芳\n").rows == [.term("張偉"), .term("王芳")])
    }

    @Test func overTheRowLimit() {
        let words = (0..<1_500).map { "Term" + letterCode($0, width: 3) }
        let result = parse(words.joined(separator: "\n"))
        #expect(result.rows.count == 1_000)
        #expect(result.overLimit == 500)
        // Importing the same file again adds the 500 the first import left out.
        let existing = Set(words.prefix(1_000).map { TermFold.key($0) })
        let again = VocabularyImport.parse(
            data: Data(words.joined(separator: "\n").utf8), kind: .dictionary, existing: existing)
        #expect(again.rows.count == 500)
        #expect(again.overLimit == 0)
        #expect(again.skipped[.duplicate] == 1_000)
    }

    @Test func tooLongEmptyAndPunctuationRows() {
        let long = String(repeating: "a", count: 61)
        let result = parse("\(long)\n!!!\n,right\nok\n")
        #expect(result.rows == [.term("ok")])
        #expect(result.skipped == [.tooLong: 1, .empty: 2])
        #expect(result.skippedCount == 3)
    }

    @Test func fileSizeLimit() {
        let tooLarge = Data(repeating: 0x61, count: VocabularyImport.maximumBytes + 1)
        let refused = VocabularyImport.parse(data: tooLarge, kind: .dictionary)
        #expect(refused.refusal == .tooLarge)
        #expect(refused.rows.isEmpty)
        let atLimit = Data(repeating: 0x61, count: VocabularyImport.maximumBytes)
        #expect(VocabularyImport.parse(data: atLimit, kind: .dictionary).refusal == nil)
    }

    @Test func fileReaderUsesTheOpenedLengthAtTheByteLimit() throws {
        let manager = FileManager.default
        let url = manager.temporaryDirectory.appending(path: "halo-vocabulary-\(UUID().uuidString).txt")
        defer { try? manager.removeItem(at: url) }
        let atLimit = Data(repeating: 0x61, count: 3_145_728)
        try atLimit.write(to: url)
        #expect(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == atLimit.count)
        #expect(VocabularyImport.readFile(at: url) == .success(atLimit))

        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seek(toOffset: UInt64(atLimit.count))
        try writer.write(contentsOf: Data([0x62]))
        #expect(VocabularyImport.readFile(at: url) == .failure(.tooLarge))
    }

    @Test func fileReaderRefusesMissingAndNonRegularFiles() {
        let directory = FileManager.default.temporaryDirectory
        let missing = directory.appending(path: "halo-vocabulary-\(UUID().uuidString).txt")
        #expect(VocabularyImport.readFile(at: missing) == .failure(.unsupportedFormat))
        #expect(VocabularyImport.readFile(at: directory) == .failure(.unsupportedFormat))
    }

    @Test func binaryFileIsRefusedWithTheFormatsMessage() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let words = VocabularyImport.parse(data: png, kind: .dictionary)
        #expect(words.refusal == .unsupportedFormat)
        #expect(words.refusal?.message(for: .dictionary) == "Halo can import plain text, CSV or TSV files.")
        let snippets = VocabularyImport.parse(data: png, kind: .snippets)
        #expect(
            snippets.refusal?.message(for: .snippets)
                == "Halo can import plain text, CSV or TSV files, and Text Replacements from System Settings.")
        #expect(VocabularyImport.parse(data: Data("a\0b".utf8), kind: .dictionary).refusal == .unsupportedFormat)
    }

    @Test func snippetsWithAndWithoutHeader() {
        let expected: [ImportResult.Row] = [.snippet(trigger: "calendar link", expansion: "https://cal.example.com/30")]
        #expect(parse("trigger,expansion\ncalendar link,https://cal.example.com/30\n", .snippets).rows == expected)
        #expect(parse("calendar link,https://cal.example.com/30\n", .snippets).rows == expected)
        #expect(parse("only a trigger\n", .snippets).skipped == [.empty: 1])
        #expect(
            parse("My Address,1 Main St\n", .snippets, existing: [SnippetFold.key("my address")]).skipped
                == [.duplicate: 1])
        let long = String(repeating: "x", count: 4_001)
        #expect(parse("long,\(long)\n", .snippets).skipped == [.tooLong: 1])
    }

    /// QA personalize-2: a plain text word list is one entry per line, so a comma does not make a "sounds like" row.
    @Test func plainTextIsOneEntryPerLine() {
        let text = "word\nAcme, Inc.\nKubernetes\nSmith, John\n"
        let plain = VocabularyImport.parse(data: Data(text.utf8), kind: .dictionary, format: .plainText)
        #expect(plain.rows == [.term("Acme, Inc."), .term("Kubernetes"), .term("Smith, John")])
        #expect(plain.newWords == 3)
        #expect(plain.spellings == 0)
        // A tab still splits two columns in a plain text file, and CSV keeps its two columns.
        let tabbed = VocabularyImport.parse(data: Data("sequel\tSQL\n".utf8), kind: .dictionary, format: .plainText)
        #expect(tabbed.rows == [.alias(wrong: "sequel", right: "SQL")])
        let csv = VocabularyImport.parse(data: Data("Acme, Inc.\n".utf8), kind: .dictionary, format: .csv)
        #expect(csv.rows == [.alias(wrong: "Acme", right: "Inc.")])
        let tsv = VocabularyImport.parse(data: Data("Acme, Inc.\n".utf8), kind: .dictionary, format: .tsv)
        #expect(tsv.rows == [.term("Acme, Inc.")])
        // Snippets need two columns, so a plain text snippet list stays CSV.
        let snippets = VocabularyImport.parse(data: Data("omw,On my way\n".utf8), kind: .snippets, format: .plainText)
        #expect(snippets.rows == [.snippet(trigger: "omw", expansion: "On my way")])
    }

    @Test func formatFollowsTheFileExtension() {
        #expect(VocabularyImport.Format(fileExtension: "CSV") == .csv)
        #expect(VocabularyImport.Format(fileExtension: "tsv") == .tsv)
        #expect(VocabularyImport.Format(fileExtension: "tab") == .tsv)
        #expect(VocabularyImport.Format(fileExtension: "txt") == .plainText)
        #expect(VocabularyImport.Format(fileExtension: "") == .plainText)
    }

    /// QA personalize-5: a spelling the library already has is a duplicate, and a spelling of a word the library has
    /// adds no word.
    @Test func spellingsAreCountedApartFromWords() {
        let existing: Set<String> = [TermFold.key("SQL"), VocabularyImport.aliasKey(wrong: "sequel", right: "SQL")]
        let known = parse("sequel,SQL\n", existing: existing)
        #expect(known.rows.isEmpty)
        #expect(known.skipped == [.duplicate: 1])
        #expect(known.newWords == 0)

        let more = parse("sequel,SQL\nsee quell,SQL\nkube,Kubernetes\nKubernetes\n", existing: [TermFold.key("SQL")])
        #expect(
            more.rows == [
                .alias(wrong: "sequel", right: "SQL"), .alias(wrong: "see quell", right: "SQL"),
                .alias(wrong: "kube", right: "Kubernetes"),
            ])
        // Kubernetes arrives with its spelling, so the later row of the word alone is a duplicate.
        #expect(more.skipped == [.duplicate: 1])
        #expect(more.newWords == 1)
        #expect(more.spellings == 3)
    }

    /// QA personalize-4: a Text Replacements shortcut keeps its punctuation only when typed; spoken, ";email" would
    /// fire on every "email".
    @Test func typedShortcutTriggersAreSkipped() throws {
        let list: [[String: String]] = [
            ["shortcut": ";email", "phrase": "me@example.com"], ["shortcut": "@thanks", "phrase": "Thanks so much!"],
            ["shortcut": "addr;", "phrase": "1 Main St"], ["shortcut": "C++", "phrase": "cpp"],
            ["shortcut": "omw", "phrase": "On my way!"], ["shortcut": "don't forget", "phrase": "Remember"],
            ["shortcut": "wi-fi password", "phrase": "hunter2"],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        let result = VocabularyImport.parse(data: data, kind: .snippets)
        #expect(
            result.rows == [
                .snippet(trigger: "omw", expansion: "On my way!"),
                .snippet(trigger: "don't forget", expansion: "Remember"),
                .snippet(trigger: "wi-fi password", expansion: "hunter2"),
            ])
        #expect(result.skipped == [.typedShortcut: 4])
        #expect(parse(";sig,Best\n", .snippets).skipped == [.typedShortcut: 1])
    }

    @Test func edgePunctuation() {
        for trigger in [";email", "@thanks", "addr;", "C++", "C#", ".sig", "  ;sig  ", "(cal)"] {
            #expect(SnippetFold.hasEdgePunctuation(trigger), "\(trigger)")
        }
        for trigger in [
            "omw", "my address", "My Address!", "e.g.", "wi-fi password", "don't forget", "住所", "🎉 party", "", "  ",
        ] {
            #expect(!SnippetFold.hasEdgePunctuation(trigger), "\(trigger)")
        }
    }

    @Test func textReplacementsPropertyList() throws {
        let list: [[String: String]] = [["shortcut": "omw", "phrase": "On my way!"]]
        for format: PropertyListSerialization.PropertyListFormat in [.xml, .binary] {
            let data = try PropertyListSerialization.data(fromPropertyList: list, format: format, options: 0)
            let result = VocabularyImport.parse(data: data, kind: .snippets)
            #expect(result.rows == [.snippet(trigger: "omw", expansion: "On my way!")])
            #expect(VocabularyImport.parse(data: data, kind: .dictionary).refusal == .unsupportedFormat)
        }
    }
}
