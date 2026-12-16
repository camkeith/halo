import CoreGraphics
import HaloUI
import Testing

/// The hub's shelf rows: fail-closed outcomes, the word-boundary cut and the Copy button (improve-notch-island
/// D14, D15, task 6.3).
@Suite struct NotchShelfTests {
    /// 7 pt per character, so widths are exact.
    private static func measure(_ text: String) -> CGFloat { CGFloat(text.count) * 7 }

    private static func row(
        _ id: String, _ outcome: DictationItemOutcome?, preview: String = "Ship notes", hasCopyText: Bool = true
    ) -> NotchShelfRow {
        NotchShelfRow(
            id: id, time: "13:41", app: "Slack", duration: 12, preview: preview, outcome: outcome,
            hasCopyText: hasCopyText)
    }

    private static func items(
        _ rows: [NotchShelfRow], last: String? = nil, limit: Int = 3, showWords: Bool = true,
        hovered: String? = nil, focused: String? = nil, copied: Set<String> = []
    ) -> [NotchShelf.Item] {
        NotchShelf.items(
            rows: rows, lastDictationID: last, limit: limit, showWords: showWords, hovered: hovered,
            focused: focused, copied: copied, measure: measure)
    }

    @Test func everyOutcomeFailsClosed() {
        let cases: [(DictationItemOutcome?, Bool)] = [
            (.inserted, true), (.insertedUnverified, true), (.copied, true), (.cancelled, true), (.held, false),
            (.failed, false), (.recovered, false), (nil, false),
        ]
        for (outcome, previewable) in cases {
            #expect(NotchShelf.showsPreview(outcome) == previewable)
            let item = Self.items([Self.row("a", outcome)], hovered: "a")[0]
            if previewable {
                #expect(item.text == "Ship notes")
                #expect(item.style == .words)
                #expect(item.showsCopy)
                #expect(item.accessibilityActions == ["Copy"])
                #expect(item.accessibilityLabel == "Dictation from 13:41 in Slack: Ship notes")
            } else {
                #expect(item.text == "Not inserted \u{00B7} 13:41")
                #expect(item.style == .meta)
                #expect(!item.showsCopy)
                #expect(item.accessibilityActions.isEmpty)
                #expect(!item.accessibilityLabel.contains("Ship notes"))
            }
        }
    }

    @Test func skipsTheLastDictationAndTakesUpToTheLimit() {
        let rows = ["a", "b", "c", "d"].map { Self.row($0, .inserted) }
        #expect(Self.items(rows, last: "a").map(\.id) == ["b", "c", "d"])
        #expect(Self.items(rows, last: "a", limit: 2).map(\.id) == ["b", "c"])
        #expect(Self.items(rows, last: "z").map(\.id) == ["a", "b", "c"])
        #expect(Self.items(rows, limit: 0).isEmpty)
    }

    @Test func withoutWordsTheRowShowsAppAndLength() {
        let item = Self.items([Self.row("a", .inserted, preview: "Secret words")], showWords: false)[0]
        #expect(item.text == "Slack \u{00B7} 0:12")
        #expect(item.style == .meta)
        #expect(item.accessibilityLabel == "Dictation from 13:41 in Slack")
        #expect(item.accessibilityActions == ["Copy"])
    }

    @Test(arguments: [true, false]) func copyAvailabilityIsIndependentOfThePreview(showWords: Bool) {
        let rows = [
            Self.row("blank-correction", .inserted, preview: "", hasCopyText: false),
            Self.row("words-beyond-preview", .inserted, preview: String(repeating: " ", count: 200)),
        ]
        let items = Self.items(
            rows, showWords: showWords, hovered: "blank-correction", focused: "words-beyond-preview")
        #expect(items.map(\.id) == rows.map(\.id))
        #expect(items.map(\.style) == (showWords ? [.words, .words] : [.meta, .meta]))
        #expect(items.map(\.showsCopy) == [false, true])
        #expect(items.map(\.accessibilityActions) == [[], ["Copy"]])
    }

    @Test func previewsAreCutAtAWordBoundary() {
        let long = String(repeating: "word ", count: 20) + "end"
        let item = Self.items([Self.row("a", .inserted, preview: long)])[0]
        #expect(item.text.hasSuffix("word\u{2026}"))
        #expect(Self.measure(item.text) <= NotchShelf.previewWidth)
        #expect(!item.text.contains("wor\u{2026}"))
        #expect(WordCut.cut("one two three", lines: 1, width: 100, measure: Self.measure) == "one two three")
        #expect(WordCut.cut("one two three", lines: 1, width: 56, measure: Self.measure) == "one two\u{2026}")
        #expect(
            WordCut.cut("one two three four", lines: 2, width: 56, measure: Self.measure) == "one two three\u{2026}")
        #expect(WordCut.cut("unbreakable", lines: 1, width: 21, measure: Self.measure) == "\u{2026}")
    }

    @Test func copyShowsForAFocusedRowWithoutHover() {
        let rows = [Self.row("a", .inserted), Self.row("b", .copied)]
        let idle = Self.items(rows)
        #expect(idle.allSatisfy { !$0.showsCopy })
        let focused = Self.items(rows, focused: "b")
        #expect(focused.map(\.showsCopy) == [false, true])
        let hovered = Self.items(rows, hovered: "a")
        #expect(hovered.map(\.showsCopy) == [true, false])
        #expect(Self.items([Self.row("c", .held)], focused: "c")[0].showsCopy == false)
    }

    @Test func aCopiedRowKeepsCopyWithoutHoverAndKeepsTheCopyAction() {
        let rows = [Self.row("a", .inserted), Self.row("b", .inserted)]
        let copied = Self.items(rows, copied: ["b"])
        #expect(copied.map(\.showsCopy) == [false, true])
        #expect(copied.map(\.copyConfirmed) == [false, true])
        #expect(copied[1].accessibilityActions == ["Copy"])
        let held = Self.items([Self.row("c", .held)], copied: ["c"])
        #expect(!held[0].showsCopy && !held[0].copyConfirmed)
        #expect(held[0].accessibilityActions.isEmpty)
    }
}
