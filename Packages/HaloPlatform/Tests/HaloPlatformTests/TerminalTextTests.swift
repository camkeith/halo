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
}
