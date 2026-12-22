#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import SwiftUI

    /// The voice command panel's states for `make snapshots` (add-voice-commands task 1.20), over a plain ground.
    @MainActor enum CommandFixtures {
        static let entries: [(name: String, make: @MainActor () -> NSWindow)] = [
            ("command-panel-loading", { window(write(.working(.loading, .blocks([])))) }),
            (
                "command-panel-writing-table",
                { window(write(.working(.writing, .blocks([.table(header: header, rows: Array(rows.prefix(2)))])))) }
            ),
            ("command-panel-review-table", { window(write(.result(.blocks([.table(header: header, rows: rows)])))) }),
            (
                "command-panel-review-diff",
                {
                    window(
                        change(
                            "Make this shorter",
                            .result(
                                .difference([
                                    .init(kind: .unchanged, text: "We meet "),
                                    .init(kind: .removed, text: "at some point during the day "),
                                    .init(kind: .unchanged, text: "on Friday to plan the garden "),
                                    .init(kind: .removed, text: "together with everybody who is "),
                                    .init(kind: .inserted, text: "with everybody "),
                                    .init(kind: .unchanged, text: "interested."),
                                ]))))
                }
            ),
            (
                "command-panel-review-side-by-side",
                {
                    window(
                        change(
                            "Make this formal",
                            .result(
                                .sideBySide(
                                    original: "hey jon can u send me the floor plan by friday thx",
                                    proposed: "Dear Jon,\n\nCould you please send me the floor plan by Friday?")),
                            warnings: [.greetingOrSignOff]))
                }
            ),
            (
                "command-panel-warnings",
                {
                    let total = rows + [["Total", "", "$1,540"]]
                    return window(
                        write(
                            .result(.blocks([.table(header: header, rows: total)])),
                            warnings: [.notInSource(["$1,540"])]))
                }
            ),
            (
                "command-panel-declined",
                {
                    window(
                        write(
                            .result(.blocks([.text("I'm sorry, but I can't help with that.")])),
                            warnings: [.declined]))
                }
            ),
            (
                "command-panel-text-changed",
                {
                    var state = change(
                        "Make this shorter",
                        .result(
                            .difference([
                                .init(kind: .unchanged, text: "We meet on Friday"),
                                .init(kind: .removed, text: " to plan the garden together"),
                                .init(kind: .unchanged, text: "."),
                            ])))
                    state.refusal = .textChanged
                    return window(state)
                }
            ),
            ("command-panel-app-diff", { window(app(appDiff)) }),
            (
                "command-panel-selection-changed",
                {
                    var state = app(appDiff)
                    state.refusal = .selectionChanged
                    return window(state)
                }
            ),
            (
                "command-panel-typed-empty",
                {
                    window(
                        CommandPanelState(instruction: "", kind: .write, content: .typing, source: .command))
                }
            ),
            (
                "command-panel-draft",
                {
                    window(
                        draft(
                            .result(
                                .blocks([
                                    .text("Hi Jon,\n\nFriday at 14:30 works for me. I'll bring the floor plan.")
                                ])),
                            warnings: [.notInSource(["14:30"])]))
                }
            ),
            (
                "command-panel-question-kept",
                {
                    window(
                        CommandPanelState(
                            instruction: "When is the rent due?", kind: .write, content: .message(.quickAskBusy),
                            startedAt: started, source: .command))
                }
            ),
            ("command-panel-failed", { window(write(.message(.unusable))) }),
            (
                "command-panel-withheld",
                {
                    window(
                        write(
                            .withheld(
                                .blocks([.text("The supplier offers 500 boxes; pay at https://example.com/pay today.")])
                            )))
                }
            ),
            ("command-panel-no-model", { window(write(.message(.noModel))) }),
            ("command-panel-write-needs-larger-model", { window(write(.message(.writeNeedsLargerModel))) }),
            ("command-panel-too-long", { window(change("Make this shorter", .message(.tooMuchText))) }),
            (
                "command-panel-editing",
                {
                    var state = write(.result(.blocks([.table(header: header, rows: rows)])))
                    state.isEditing = true
                    return window(state)
                }
            ),
        ]

        private static let started = Date(timeIntervalSince1970: 0)
        private static let header = ["What", "Who", "Cost"]
        private static let rows = [
            ["Order the tiles for the kitchen", "Cameron", "$1,200"], ["Call the plumber", "Jon", ""],
            ["Rent the floor sander", "Jon", "$340"],
        ]

        private static func write(
            _ content: CommandPanelState.Content, warnings: [CommandGuard.Warning] = []
        ) -> CommandPanelState {
            CommandPanelState(
                instruction: "Make a table from this note", kind: .write, content: content, warnings: warnings,
                startedAt: started)
        }

        private static func change(
            _ instruction: String, _ content: CommandPanelState.Content, warnings: [CommandGuard.Warning] = []
        ) -> CommandPanelState {
            CommandPanelState(
                instruction: instruction, kind: .change, content: content, warnings: warnings, startedAt: started)
        }

        /// Nothing selected in Mail (slice 3): new text from the command alone, with the checks naming "your command".
        private static func draft(
            _ content: CommandPanelState.Content, warnings: [CommandGuard.Warning] = []
        ) -> CommandPanelState {
            CommandPanelState(
                instruction: "Write to Jon that Friday works and I'll bring the floor plan", kind: .write,
                content: content, warnings: warnings, startedAt: started, source: .command)
        }

        /// Text selected in Mail (slice 2): a change, with the checks naming "your text".
        private static let appDiff = CommandPanelState.Content.result(
            .difference([
                .init(kind: .removed, text: "hey jon can u "),
                .init(kind: .inserted, text: "Hi Jon, could you "),
                .init(kind: .unchanged, text: "send me the floor plan by "),
                .init(kind: .removed, text: "friday thx"),
                .init(kind: .inserted, text: "Friday? Thanks!"),
            ]))

        private static func app(_ content: CommandPanelState.Content) -> CommandPanelState {
            CommandPanelState(
                instruction: "Make this friendlier", kind: .change, content: content, startedAt: started,
                source: .text)
        }

        private static func window(_ state: CommandPanelState) -> NSWindow {
            let margin = HaloTokens.Spacing.xl
            let width = CommandPanelFrame.width
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width + 2 * margin, height: 200),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            let panel = CommandPanelView(
                state: state, instruction: .constant(state.instruction),
                actions: .init(resize: { [weak window] height in
                    window?.setContentSize(NSSize(width: width + 2 * margin, height: height + 2 * margin))
                }), now: started.addingTimeInterval(4))
            let hosting = NSHostingView(
                rootView: ZStack {
                    HaloTokens.Color.ground.color
                    panel.padding(margin)
                })
            hosting.sizingOptions = []
            window.contentView = hosting
            return window
        }
    }
#endif
