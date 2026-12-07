import Foundation
import HaloNotes
import Testing

@Suite struct MentionFinderTests {
    @Test func aliasMention() {
        let text = "Bob said yes"
        let found = MentionFinder.mentions(of: ["Robert Chen", "Bob"], in: text)
        #expect(found == [NSRange(location: 0, length: 3)])
        let linked = MentionLinker.link(occurrence: found[0], in: text, title: "Robert Chen")
        #expect(linked.text == "[[Robert Chen|Bob]] said yes")
    }

    @Test func notInsideCode() {
        #expect(MentionFinder.mentions(of: ["Bob"], in: "Ask `Bob` later").isEmpty)
        #expect(MentionFinder.mentions(of: ["Bob"], in: "```\nBob\n```\n").isEmpty)
        #expect(MentionFinder.mentions(of: ["Bob"], in: "    Bob in indented code\n").isEmpty)
    }

    @Test func notInsideLinksTagsOrFrontMatter() {
        #expect(MentionFinder.mentions(of: ["Bob"], in: "See [[Bob]] and [Bob](https://example.com)").isEmpty)
        #expect(MentionFinder.mentions(of: ["Bob"], in: "tagged #bob").isEmpty)
        let text = "---\nowner: Bob\n---\nBob is here"
        #expect(MentionFinder.mentions(of: ["Bob"], in: text) == [NSRange(location: 19, length: 3)])
    }

    @Test func partialWordIsNotAMention() {
        #expect(MentionFinder.mentions(of: ["Bob"], in: "Bobby and sBob and Bob_x").isEmpty)
        #expect(
            MentionFinder.mentions(of: ["Bob"], in: "(bob), BOB!") == [
                NSRange(location: 1, length: 3), NSRange(location: 7, length: 3),
            ])
    }

    @Test func longerTermWinsAnOverlap() {
        let text = "Robert Chen and Robert"
        #expect(
            MentionFinder.mentions(of: ["Robert", "Robert Chen"], in: text) == [
                NSRange(location: 0, length: 11), NSRange(location: 16, length: 6),
            ])
    }

    @Test func emojiNeighboursAreWordBoundaries() {
        let text = "👋Bob👍"
        #expect(MentionFinder.mentions(of: ["bob"], in: text) == [NSRange(location: 2, length: 3)])
    }
}
