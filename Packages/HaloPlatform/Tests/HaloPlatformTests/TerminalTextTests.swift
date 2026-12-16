import HaloPlatform
import Testing

struct TerminalTextTests {
    @Test func twoLinesJoinWithASpace() {
        #expect(TerminalText.shape("ls\nla\n") == "ls la")
    }

    @Test func carriageReturnLineEndings() {
        #expect(TerminalText.shape("ls\r\nla\r\n") == "ls la")
        #expect(TerminalText.shape("ls\rla\r") == "ls la")
    }

    @Test func noTrailingSpace() {
        #expect(TerminalText.shape("git status \n") == "git status")
        #expect(TerminalText.shape("echo hi") == "echo hi")
    }

    @Test func blankLinesAndSpacesAroundABreakCollapse() {
        #expect(TerminalText.shape("one \n\n two\n\n") == "one two")
    }

    @Test func onlyBreaksGiveNothing() {
        #expect(TerminalText.shape("\n\r\n") == "")
    }

    /// Ctrl-O (operate-and-get-next) and a bracketed-paste end sequence cannot reach the shell (add-personalization).
    @Test func controlCharactersAreRemoved() {
        #expect(TerminalText.shape("echo hi\u{0F}") == "echo hi")
        #expect(TerminalText.shape("a\u{1B}[201~b") == "a[201~b")
        #expect(TerminalText.shape("a\tb\u{7F}\u{85}c") == "a bc")
    }
}
