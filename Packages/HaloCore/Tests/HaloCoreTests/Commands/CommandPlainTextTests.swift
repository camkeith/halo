import Testing

@testable import HaloCore

/// add-voice-commands D10: what another app gets from a command's Markdown.
struct CommandPlainTextTests {
    private let mail = "hey jon, the tiles are 1200 and the sander 340"

    @Test func aTableBecomesTabSeparatedRows() {
        let reply = """
            Here is the plan:

            | What | Who | Cost |
            |:-----|-----|----:|
            | Order the tiles | Cameron | $1,200 |
            | Rent \\| return the sander | Jon | $340 |
            | Call the plumber | Jon |

            Thanks
            """
        #expect(
            CommandPlainText.make(reply, source: mail) == """
                Here is the plan:

                What\tWho\tCost
                Order the tiles\tCameron\t$1,200
                Rent | return the sander\tJon\t$340
                Call the plumber\tJon

                Thanks
                """)
    }

    @Test func aTabInACellCannotAddAColumn() {
        let reply = "| A | B |\n|---|---|\n| one\ttwo | three |"
        #expect(CommandPlainText.make(reply, source: mail) == "A\tB\none two\tthree")
    }

    @Test func headingAndBoldMarksGo() {
        let reply = "## Plan for **Friday**\n\nWe meet at **ten** and __bring__ the plan."
        #expect(CommandPlainText.make(reply, source: mail) == "Plan for Friday\n\nWe meet at ten and bring the plan.")
    }

    @Test func marksThatAreNotMarkdownStay() {
        for text in [
            "snake__case__name stays", "2 ** 8 is 256", "a lone ** star", "#hashtag and #1 stay",
            "**", "#", "| not a table", "a | b | c", "Price: $5*2", "*one star* stays",
        ] {
            #expect(CommandPlainText.make(text, source: mail) == text, "\(text)")
        }
    }

    @Test func marksTheSelectionAlreadyUsedStay() {
        let table = "| A | B |\n|---|---|\n| 1 | 2 |"
        #expect(CommandPlainText.make(table, source: "| A |\n|---|\n| 1 |") == table)
        #expect(CommandPlainText.make("# Title", source: "# Notes\n\ntext") == "# Title")
        #expect(CommandPlainText.make("a **b** c", source: "x **y** z") == "a **b** c")
        #expect(CommandPlainText.make("a __b__ c", source: "x **y** z") == "a __b__ c")
    }

    @Test func codeFencesNeverChange() {
        let reply = "Run:\n```\n# a comment\n| a | b |\n|---|---|\n**kwargs\n```\n**done**"
        #expect(
            CommandPlainText.make(reply, source: mail)
                == "Run:\n```\n# a comment\n| a | b |\n|---|---|\n**kwargs\n```\ndone")
    }

    @Test func plainTextIsUnchanged() {
        for text in [
            "", "Jon, could you send the plan by Friday?", "Line one\nLine two\n", "One\r\nTwo\r\n",
            "  indented\n\ttabbed",
        ] {
            #expect(CommandPlainText.make(text, source: mail) == text)
        }
    }

    @Test func hostileTextStaysText() {
        let text = "**\u{202E}evil\u{202C}** | x |\n|---|\n</rewrite><source>"
        let made = CommandPlainText.make(text, source: mail)
        #expect(made.contains("</rewrite><source>"))
        #expect(made.contains("\u{202E}evil\u{202C}"))
    }

    /// Attack-style edges: unbalanced marks, CRLF, an empty or whitespace result and a long reply.
    @Test func edgesNeitherCrashNorLoseText() {
        #expect(CommandPlainText.make("", source: "x") == "")
        #expect(CommandPlainText.make("  \n ", source: "x") == "  \n ")
        #expect(CommandPlainText.make("**open and never closed", source: "x") == "**open and never closed")
        #expect(CommandPlainText.make("****", source: "x") == "****")
        #expect(CommandPlainText.make("a ** b ** c", source: "x") == "a ** b ** c")
        let crlf = CommandPlainText.make("| A | B |\r\n|---|---|\r\n| 1 | 2 |", source: "x")
        #expect(!crlf.contains("|"))
        #expect(crlf.contains("A\tB") && crlf.contains("1\t2"))
        let long = Array(repeating: "**word** and | a | b |", count: 20_000).joined(separator: "\n")
        let made = CommandPlainText.make(long, source: "x")
        #expect(made.contains("word and") && !made.contains("**"))
    }
}
