import Testing

@testable import HaloCore

@Suite struct CommandBlocksTests {
    private let reply = """
        ## Plan

        Two things are open.

        | Who | What \\| where | When |
        | :-- | --- | --: |
        | Cameron | Tiles | Friday |
        | Jon | Plumber |
        | Jon | Sink | Monday | extra |

        - [ ] Ask Jon
        | not a table
        Done.
        ```
        | a |
        | - |
        ```
        """

    @Test func aFinishedReply() {
        #expect(
            CommandBlocks.split(reply, finished: true) == [
                .text("## Plan\n\nTwo things are open."),
                .table(
                    header: ["Who", "What | where", "When"],
                    rows: [
                        ["Cameron", "Tiles", "Friday"], ["Jon", "Plumber", ""], ["Jon", "Sink", "Monday", "extra"],
                    ]),
                .text("- [ ] Ask Jon\n| not a table\nDone.\n```\n| a |\n| - |\n```"),
            ])
    }

    @Test func everyPrefixOnlyGrows() {
        var previous: [CommandBlocks.Block] = []
        for count in 0...reply.count {
            let blocks = CommandBlocks.split(String(reply.prefix(count)), finished: false)
            #expect(blocks.count >= previous.count)
            for (index, (before, after)) in zip(previous, blocks).enumerated() {
                if index < previous.count - 1 {
                    #expect(before == after)
                    continue
                }
                switch (before, after) {
                case (.text(let before), .text(let after)): #expect(after.hasPrefix(before))
                case (.table(let header, let before), .table(let same, let after)):
                    #expect(header == same)
                    #expect(after.starts(with: before))
                default: Issue.record("A block changed its kind at \(count)")
                }
            }
            for case .text(let text) in blocks {
                #expect(!text.contains("--"))
                #expect(!text.contains("Who"))
            }
            previous = blocks
        }
        #expect(previous.count == 3)
    }

    @Test func aRowAppearsWhenItsLineEnds() {
        let head = "| A | B |\n| - | - |\n"
        #expect(CommandBlocks.split("| A | B |", finished: false) == [])
        #expect(CommandBlocks.split("| A | B |\n| - | -", finished: false) == [])
        #expect(CommandBlocks.split(head, finished: false) == [.table(header: ["A", "B"], rows: [])])
        #expect(CommandBlocks.split(head + "| 1 | 2 |", finished: false) == [.table(header: ["A", "B"], rows: [])])
        #expect(
            CommandBlocks.split(head + "| 1 | 2 |\n", finished: false)
                == [.table(header: ["A", "B"], rows: [["1", "2"]])])
        #expect(
            CommandBlocks.split(head + "| 1 | 2 |", finished: true)
                == [.table(header: ["A", "B"], rows: [["1", "2"]])])
    }

    @Test func aStoppedReplyKeepsOnlyWhatWasShown() {
        #expect(CommandBlocks.shown("Plan\n\n| A |\n| - |\n| 1 |\n| 2") == "Plan\n\n| A |\n| - |\n| 1 |")
        #expect(CommandBlocks.shown("Plan\n\n| A | B |\n| -") == "Plan")
        #expect(CommandBlocks.shown("Half a sent") == "Half a sent")
    }

    @Test(arguments: ["| A | B |\n| - |\nx", "| A |\n| text |\nx", "| A |\n| :-:- |\nx"])
    func barsWithoutAFittingSeparatorAreText(_ text: String) {
        #expect(CommandBlocks.split(text, finished: true) == [.text(text)])
    }

    @Test func windowsLineEnds() {
        #expect(
            CommandBlocks.split("| A |\r\n| - |\r\n| 1 |\r\n", finished: true) == [.table(header: ["A"], rows: [["1"]])]
        )
    }
}
