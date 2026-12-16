import Foundation
import HaloNotes
import Testing

/// `FrontMatterReader`, `FrontMatterEditor` and `PropertyType` (design D4). The
/// store half of "Typed properties" (one type per name across the library) is
/// task 6.3; here the scenarios are checked as values.
@Suite struct FrontMatterTests {
    func property(_ name: String, in text: String) throws -> Property {
        try #require(FrontMatterReader.read(text).first { $0.name == name })
    }

    // MARK: Typed properties

    @Test func firstUseSetsTheType() throws {
        let due = try property("due", in: "---\ndue: 2026-12-10\n---\n")
        #expect(due.value == .scalar("2026-12-10"))
        #expect(due.inferredType == .date)
        #expect(PropertyType.infer(name: "due", value: due.value) == .date)
    }

    @Test func mismatchedValueIsKept() throws {
        let text = "---\ndue: next week\n---\nBody\n"
        let due = try property("due", in: text)
        #expect(due.value == .scalar("next week"))
        #expect(due.inferredType == .text)
        #expect(!PropertyType.date.fits(due.value))
        #expect(PropertyType.text.fits(due.value))
    }

    @Test func inferenceForEveryType() {
        let cases: [(String, PropertyType)] = [
            ("hello", .text), ("42", .number), ("-3.5", .number), ("1e5", .text), ("true", .checkbox),
            ("false", .checkbox), ("True", .text), ("yes", .text), ("2026-12-10", .date),
            ("2026-12-10T14:02", .date), ("2026-12-10T14:02:09", .date), ("2026-13-01", .text),
            ("2026-12-10T25:00", .text), ("2026-12-10 14:02", .text), ("[[Plan]]", .link), ("[[Plan]] and", .text),
        ]
        for (value, type) in cases {
            #expect(PropertyType.infer(name: "p", value: .scalar(value)) == type, "\(value)")
        }
        #expect(PropertyType.infer(name: "p", value: .list(["a", "b"])) == .list)
        #expect(PropertyType.infer(name: "p", value: .list(["[[a]]", "[[b#c]]"])) == .link)
        #expect(PropertyType.infer(name: "p", value: .empty) == .text)
        #expect(PropertyType.infer(name: "p", value: .unsupported("p: |")) == nil)
        #expect(PropertyType.infer(name: "Tags", value: .scalar("one")) == .list)
        #expect(PropertyType.infer(name: "aliases", value: .scalar("A")) == .list)
        #expect(PropertyType.infer(name: "cssclasses", value: .scalar("wide")) == .list)
    }

    @Test func checkboxAcceptsOnlyTrueAndFalse() {
        #expect(PropertyType.checkbox.fits(.scalar("true")))
        #expect(PropertyType.checkbox.fits(.scalar("false")))
        for value in ["yes", "no", "True", "1", "on"] {
            #expect(!PropertyType.checkbox.fits(.scalar(value)), "\(value)")
        }
        #expect(PropertyType.checkbox.fits(.empty))
    }

    @Test func fitsForListsLinksAndNumbers() {
        #expect(PropertyType.list.fits(.list(["a"])))
        #expect(PropertyType.list.fits(.scalar("a")))
        #expect(!PropertyType.number.fits(.list(["1"])))
        #expect(PropertyType.link.fits(.list(["[[a]]", "[[b]]"])))
        #expect(!PropertyType.link.fits(.list(["[[a]]", "b"])))
        #expect(PropertyType.number.fits(.scalar("12.5")))
        #expect(!PropertyType.number.fits(.scalar("12,5")))
        #expect(!PropertyType.text.fits(.unsupported("x: &a")))
    }

    // MARK: Reading the subset

    @Test func flowAndBlockLists() throws {
        let text = """
            ---
            flow: [a, "b c", 'd''e', "[[Plan]]"]
            empty: []
            block:
              - one
              - "two words"
            - three
            ---
            """
        let flow = try property("flow", in: text)
        #expect(flow.value == .list(["a", "b c", "d'e", "[[Plan]]"]))
        #expect(!flow.isBlockList)
        #expect(flow.valueRanges.map { (text as NSString).substring(with: $0) } == ["a", "b c", "d''e", "[[Plan]]"])
        #expect(try property("empty", in: text).value == .list([]))
        let block = try property("block", in: text)
        #expect(block.value == .list(["one", "two words", "three"]))
        #expect(block.isBlockList)
        #expect((text as NSString).substring(with: block.range) == "block:\n  - one\n  - \"two words\"\n- three\n")
    }

    @Test func quotedLinksAndScalars() throws {
        let text = """
            ---
            owner: "[[Cameron]]"
            bare: [[Roadmap]]
            related:
              - "[[Q1 planning#Budget]]"
            quoted: "a \\"b\\" \\\\ c"
            single: 'it''s'
            comment: value # trailing comment
            colon: 12:30
            ---
            """
        #expect(try property("owner", in: text).inferredType == .link)
        #expect(try property("bare", in: text).value == .scalar("[[Roadmap]]"))
        #expect(try property("related", in: text).inferredType == .link)
        #expect(try property("quoted", in: text).value == .scalar("a \"b\" \\ c"))
        #expect(try property("single", in: text).value == .scalar("it's"))
        #expect(try property("comment", in: text).value == .scalar("value"))
        #expect(try property("colon", in: text).value == .scalar("12:30"))
    }

    @Test func unsupportedYAMLIsKeptVerbatim() throws {
        let text = """
            ---
            base: &anchor
              color: graphite
            ref: *anchor
            summary: |
              line one

              line two
            folded: >
              text
            map:
              nested: value
            open: "unterminated
            flowmap: {a: 1}
            status: draft
            ---
            """
        let properties = FrontMatterReader.read(text)
        #expect(properties.map(\.name) == ["base", "ref", "summary", "folded", "map", "open", "flowmap", "status"])
        #expect(properties.filter(\.isSupported).map(\.name) == ["status"])
        let summary = try property("summary", in: text)
        #expect(summary.value == .unsupported("summary: |\n  line one\n\n  line two"))
        #expect(summary.inferredType == nil)
    }

    @Test func noFrontMatterHasNoProperties() {
        #expect(FrontMatterReader.read("# Title\n\nkey: value\n").isEmpty)
        #expect(FrontMatterReader.read("").isEmpty)
    }

    // MARK: Editing

    @Test func propertyEditLeavesUnknownYAMLAlone() {
        let text = """
            ---
            base: &defaults
              color: graphite
            summary: |
              A multi-line scalar
              kept as written.
            status: draft
            ref: *defaults
            ---
            Body stays.

            """
        let edited = FrontMatterEditor.setValue(.scalar("done"), for: "status", in: text)
        #expect(edited == text.replacingOccurrences(of: "status: draft\n", with: "status: done\n"))
        #expect(Data(edited.utf8).count == Data(text.utf8).count - 1)
    }

    @Test func setValueKeepsTheKeySpellingAndLineEndings() {
        let text = "---\r\nStatus: draft\r\nnext: 1\r\n---\r\nBody"
        let edited = FrontMatterEditor.setValue(.scalar("in review"), for: "status", in: text)
        #expect(edited == "---\r\nStatus: in review\r\nnext: 1\r\n---\r\nBody")
    }

    @Test func setValueAddsAKeyBeforeTheClosingLine() {
        let text = "---\ntitle: Plan\n---\nBody"
        #expect(
            FrontMatterEditor.setValue(.scalar("2026-12-10"), for: "due", in: text)
                == "---\ntitle: Plan\ndue: 2026-12-10\n---\nBody")
    }

    @Test func setValueQuotesWhatYAMLWouldMisread() {
        let text = "---\na: 1\n---\n"
        func set(_ value: String) -> String {
            FrontMatterEditor.setValue(.scalar(value), for: "a", in: text)
        }
        #expect(set("[[Plan]]") == "---\na: \"[[Plan]]\"\n---\n")
        #expect(set("#tag") == "---\na: \"#tag\"\n---\n")
        #expect(set("key: value") == "---\na: \"key: value\"\n---\n")
        #expect(set("say \"hi\"") == "---\na: say \"hi\"\n---\n")
        #expect(set("") == "---\na: \"\"\n---\n")
        #expect(FrontMatterEditor.setValue(.empty, for: "a", in: text) == "---\na:\n---\n")
    }

    @Test func editsCreateFrontMatterWhenAbsent() {
        #expect(
            FrontMatterEditor.addListValue("review", to: "tags", in: "Body\n") == "---\ntags:\n  - review\n---\nBody\n")
        #expect(FrontMatterEditor.setValue(.scalar("x"), for: "a", in: "") == "---\na: x\n---\n")
        #expect(
            FrontMatterEditor.setValue(.scalar("x"), for: "a", in: "\u{FEFF}Body\r\nMore")
                == "\u{FEFF}---\r\na: x\r\n---\r\nBody\r\nMore")
    }

    @Test func blockListEditsTouchOnlyTheirLine() {
        let text = "---\ntags:\n    - one\n    - two\nnext: x\n---\nBody"
        #expect(
            FrontMatterEditor.addListValue("three", to: "tags", in: text)
                == "---\ntags:\n    - one\n    - two\n    - three\nnext: x\n---\nBody")
        #expect(FrontMatterEditor.addListValue("ONE", to: "tags", in: text) == text)
        #expect(
            FrontMatterEditor.removeListValue("one", from: "tags", in: text)
                == "---\ntags:\n    - two\nnext: x\n---\nBody")
        #expect(FrontMatterEditor.removeListValue("missing", from: "tags", in: text) == text)
    }

    @Test func flowListEditsKeepTheFlowStyle() {
        let text = "---\ntags: [a, b]\n---\n"
        #expect(FrontMatterEditor.addListValue("c", to: "tags", in: text) == "---\ntags: [a, b, c]\n---\n")
        #expect(FrontMatterEditor.removeListValue("a", from: "tags", in: text) == "---\ntags: [b]\n---\n")
    }

    @Test func scalarBecomesAListAndRemovalEmptiesIt() {
        let text = "---\ntags: work\n---\n"
        #expect(FrontMatterEditor.addListValue("home", to: "tags", in: text) == "---\ntags:\n  - work\n  - home\n---\n")
        #expect(FrontMatterEditor.removeListValue("work", from: "tags", in: text) == "---\ntags:\n---\n")
    }

    @Test func removeKeyRemovesItsLines() {
        let text = "---\na: 1\nlist:\n  - x\n  - y\nb: 2\n---\n"
        #expect(FrontMatterEditor.removeKey("list", in: text) == "---\na: 1\nb: 2\n---\n")
        #expect(FrontMatterEditor.removeKey("missing", in: text) == text)
    }

    @Test func unsupportedValuesAreNotEditedAsLists() {
        let text = "---\ntags: &t [a]\n---\n"
        #expect(FrontMatterEditor.addListValue("b", to: "tags", in: text) == text)
    }
}
