import HaloCore
import Testing

@Suite struct FinenessTests {
    private static func words(_ count: Int, prefix: String = "w") -> [String] {
        (0..<count).map { "\(prefix)\($0)" }
    }

    @Test func identicalTextIsAllYourWords() throws {
        let fineness = try #require(Fineness.measure(raw: "send the report today", output: "send the report today"))
        #expect(fineness.perMille == 1000)
        #expect(fineness.yourPercent == 100)
        #expect(fineness.cleanedPercent == 0)
        #expect(fineness.line == "100% your words")
        #expect(fineness.compactLine == nil)
        #expect(fineness.popover == "fineness 1000")
    }

    @Test func cleanedTextKeepsTheDiffsUnchangedWords() throws {
        let fineness = try #require(
            Fineness.measure(raw: "um send the the report today", output: "Send the report today."))
        #expect(fineness.unchanged == 2)
        #expect(fineness.outputWords == 4)
        #expect(fineness.perMille == 500)
        #expect(fineness.line == "50% your words, 50% cleaned up")
        #expect(fineness.compactLine == "50% your words")
        #expect(fineness.popover == "fineness 500")
    }

    @Test func almostUnchangedIsNeverAHundredPercent() throws {
        let raw = Self.words(1_000)
        var output = raw
        output[500] = "changed"
        let fineness = try #require(
            Fineness.measure(raw: raw.joined(separator: " "), output: output.joined(separator: " ")))
        #expect(fineness.unchanged == 999)
        #expect(fineness.perMille == 999)
        #expect(fineness.line == "99% your words, 1% cleaned up")
        #expect(fineness.compactLine == "99% your words")
    }

    @Test func emptyOutputIsZero() throws {
        let fineness = try #require(Fineness.measure(raw: "send the report", output: ""))
        #expect(fineness.perMille == 0)
        #expect(fineness.line == "0% your words, 100% cleaned up")
    }

    @Test func bothEmptyIsAThousand() throws {
        let fineness = try #require(Fineness.measure(raw: "", output: "  \n"))
        #expect(fineness.perMille == 1000)
        #expect(fineness.line == "100% your words")
    }

    @Test func whitespaceOnlyDifferencesAreUnchanged() throws {
        let fineness = try #require(
            Fineness.measure(raw: "send  the\treport\ntoday", output: " send the report today "))
        #expect(fineness.perMille == 1000)
    }

    @Test func aLongPairWithOneLocalEditIsCountedExactly() throws {
        let raw = Self.words(20_000)
        var output = raw
        for index in 9_975..<10_025 { output[index] = "edit\(index)" }
        let fineness = try #require(
            Fineness.measure(raw: raw.joined(separator: " "), output: output.joined(separator: " ")))
        #expect(fineness.unchanged == 19_950)
        #expect(fineness.outputWords == 20_000)
        #expect(fineness.perMille == 997)
    }

    @Test func editsSpreadThroughALongPairAreUnknown() {
        let raw = Self.words(20_000)
        var output = raw
        for index in stride(from: 2, to: 20_000, by: 5) { output[index] = "edit\(index)" }
        #expect(Fineness.measure(raw: raw.joined(separator: " "), output: output.joined(separator: " ")) == nil)
    }
}
