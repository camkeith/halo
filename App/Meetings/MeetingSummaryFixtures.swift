#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI

    /// Fixed summary and Action items windows for `make snapshots` (add-meeting-notes), over the same invented
    /// conversation as `MeetingFixtures`, with its people told apart and one of them named (add-meeting-speakers 3.4).
    @MainActor enum MeetingSummaryFixtures {
        enum Summary {
            case written, suggested, partlyAdded, noTasks, empty, changed, writing, paused, memory, missing,
                missingSmall, inaccurate, untested, inaccurateWritten,
                short, unsupported
        }

        static func window(_ summary: Summary) -> NSWindow { window(state(summary)) }

        /// A citation followed to the transcript.
        static func cited() -> NSWindow { window(state(.written), cited: "final-0-5") }

        static func redact() -> NSWindow {
            window(state(.written), tab: .transcript, dialog: .redact(segmentID: "final-0-3"))
        }

        private static func window(
            _ summary: MeetingSummaryViewState, tab: MeetingTab? = nil, dialog: MeetingViewDialog? = nil,
            cited: String? = nil
        ) -> NSWindow {
            let input = MeetingFixtures.input(.speakers)
            var library = LibraryFixtures.shipped(.section(.meetings))
            library.path = [.item(.meeting, input.id)]
            return LibraryFixtures.window(
                library,
                ownerView: LibraryOwnerViews.fixed(
                    DictationsFixtures.state(.list), meeting: MeetingViewState.make(input), dialog: dialog,
                    summary: summary, tab: tab, cited: cited))
        }

        static func actionItems(empty: Bool = false) -> NSWindow {
            var library = LibraryFixtures.shipped(.section(.actionItems))
            library.ownerSubtitles[.actionItems] = empty ? "" : "3 to do"
            let rows: [ActionItemsViewState.Row] =
                empty
                ? []
                : actions.map { .init(action: $0, meetingID: "m1", meeting: "Launch review \u{00B7} Dec 7") } + [
                    .init(
                        action: .init(
                            line: line("w", "Hear back about the venue for the January meetup", [4]), status: .waiting,
                            owner: "Jon"), meetingID: "m2", meeting: "Community planning \u{00B7} Dec 4"),
                    .init(
                        action: .init(line: line("d", "Book the demo room", [6]), status: .done, owner: "Me"),
                        meetingID: "m2", meeting: "Community planning \u{00B7} Dec 4"),
                ]
            return LibraryFixtures.window(
                library,
                ownerView: LibraryOwnerViews.fixed(
                    DictationsFixtures.state(.list), actionItems: ActionItemsViewState(rows: rows)))
        }

        private static func state(_ summary: Summary) -> MeetingSummaryViewState {
            func made(
                _ activity: MeetingSummarizer.Activity? = nil, _ failure: MeetingSummarizer.Failure? = nil,
                short: Bool = false, model: MeetingSummaryModel = .ready(ModelRegistry.qwen35_9B),
                choices: [ModelSpec]? = [ModelRegistry.qwen35_9B], gigabytes: UInt64 = 32
            ) -> MeetingSummaryViewState {
                MeetingSummaryMapping.state(
                    record: nil, activity: activity, failure: failure, tooShort: short,
                    machine: .init(
                        model: model, choices: choices, memoryBytes: gigabytes << 30, freeBytes: 3_000_000_000),
                    speakers: .init(), defaultTemplate: .general)
            }
            switch summary {
            case .written:
                var state = made()
                state.notice = nil
                state.content = content
                return state
            case .suggested, .partlyAdded, .noTasks:
                var state = self.state(.written)
                let added = summary == .partlyAdded ? 1 : 0
                state.content?.actions = Array(found.prefix(added))
                state.content?.suggestions = summary == .noTasks ? [] : Array(found.dropFirst(added))
                if summary == .noTasks { state.content?.decisions = [] }
                return state
            case .empty:
                var state = self.state(.noTasks)
                state.content?.overview = []
                state.content?.topics = []
                return state
            case .changed:
                var state = self.state(.written)
                state.notice = .init(
                    text: "The transcript changed after this was written.", button: .summarizeAgain)
                state.content?.decisions[0].anchors = [
                    .init(id: "gone", segmentIDs: [], startMilliseconds: 71_000, quote: nil)
                ]
                return state
            case .writing: return made(.writing(part: 2, parts: 5))
            case .paused: return made(.pausedForDictation)
            case .memory: return made(.waitingForMemory, gigabytes: 16)
            case .missing: return made(model: .missing)
            case .missingSmall: return made(model: .missing, choices: [], gigabytes: 8)
            case .inaccurate: return made(model: .unsuitable(ModelRegistry.qwen35_4B))
            case .untested:
                return made(
                    model: .unsuitable(ModelRegistry.qwen36_35BA3B),
                    choices: [ModelRegistry.qwen35_9B, ModelRegistry.qwen4_35BA3B], gigabytes: 48)
            case .inaccurateWritten:
                var state = self.state(.written)
                state.notice = self.state(.inaccurate).notice
                state.canSummarize = false
                return state
            case .short: return made(short: true)
            case .unsupported: return made(nil, .unsupported)
            }
        }

        private static let moments: [(seconds: Int, quote: String)] = [
            (3, "Speaker 1: The goal today is to decide whether the export work ships this week."),
            (11, "Jon: The build is ready for a final pass."),
            (19, "Me: The large exports finished without a stall."),
            (27, "Me: The progress label still says preparing after it starts."),
            (36, "Speaker 1: We can fix it today without touching the export code."),
            (44, "Me: Then I'm comfortable shipping Thursday if support has the new help page."),
            (58, "Jon: I'll send it to you after this call so you can check the steps."),
            (71, "Me: Let's keep the rollout to ten percent for the first day."),
            (83, "Jon: I'll write that down as the plan and share it this afternoon."),
        ]

        private static func line(
            _ id: String, _ text: String, _ refs: [Int], reworded: Bool = false
        ) -> MeetingSummaryLineState {
            .init(
                id: id, text: text, isReworded: reworded,
                anchors: refs.map {
                    .init(
                        id: "\(id)-\($0)", segmentIDs: ["final-0-\($0)"],
                        startMilliseconds: moments[$0].seconds * 1_000, quote: moments[$0].quote)
                })
        }

        private static let actions: [MeetingActionState] = [
            .init(
                line: line("a1", "Check the steps on the new help page", [6], reworded: true), owner: "Me",
                dueDay: "2026-12-09"),
            .init(
                line: line("a2", "Share the rollout plan with the team", [8]), owner: "Jon",
                duePhrase: "this afternoon"),
            .init(line: line("a3", "Fix the progress label", [4])),
        ]

        /// As Halo wrote them, before anyone added one.
        private static let found: [MeetingActionState] = [
            .init(
                line: line("a1", "Send the new help page so the steps can be checked", [6]), owner: "Jon",
                duePhrase: "after this call"),
            .init(
                line: line("a2", "Share the rollout plan", [8]), owner: "Jon", duePhrase: "this afternoon",
                dueDay: "2026-12-07"),
            .init(line: line("a3", "Fix the progress label", [3, 4])),
        ]

        private static let content = MeetingSummaryViewState.Content(
            overview: [
                line(
                    "o1", "The export work is ready to ship on Thursday, once support has the new help page.", [1, 5]),
                line("o2", "Large exports finished without a stall on an old laptop.", [2]),
            ],
            decisions: [line("d1", "The rollout starts at ten percent for the first day.", [7, 8])],
            actions: actions,
            topics: [
                .init(
                    heading: "Export build",
                    lines: [
                        line("t1", "The last two fixes are in, so the build is ready for a final pass.", [1]),
                        line("t2", "The progress label keeps saying preparing after the export starts.", [3]),
                    ])
            ],
            hallmark: MeetingSummaryViewState.hallmark(
                model: "Qwen3.5-9B", milliseconds: 12_400, at: Date(timeIntervalSince1970: 1_796_683_500),
                timeZone: TimeZone(identifier: "America/Los_Angeles") ?? .gmt))
    }
#endif
