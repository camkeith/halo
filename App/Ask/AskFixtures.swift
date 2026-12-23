#if DEBUG
    import AppKit
    import HaloCore
    import HaloData
    import HaloUI
    import SwiftUI

    /// Debug-only Ask windows for `make snapshots` (add-ask D21): fixed threads, runner states, composer states,
    /// Quick Ask and the citation popovers, drawn by the shipped HaloUI views with no store, model or network.
    /// Thumbnails are drawn at runtime; no third-party image is committed.
    @MainActor
    enum AskFixtures {
        static let now = Date(timeIntervalSince1970: 1_800_000_000)
        private static let question = "What did I promise Jon about the release?"
        private static let answer: [AskBlockInput] = [
            .paragraph([
                .text("You told Jon the release deck would be ready by Friday, with the pricing slide first "),
                .anchor(1), .text("."),
            ]),
            .bullet([.text("Send the deck to Jon on Thursday evening "), .anchor(2)]),
            .bullet([.text("Move the pricing slide to the front")]),
        ]
        private static let sources = [
            AskSourceInput(
                id: 1, sourceID: "a", title: "Release planning", symbol: "waveform", time: "9:41 AM",
                excerpt: "I promised Jon the deck by Friday."),
            AskSourceInput(
                id: 2, sourceID: "b", title: "Evening notes about the deck and the pricing slide", symbol: "waveform",
                time: "6:12 PM", excerpt: "Send it Thursday evening."),
        ]

        // MARK: Entries

        static var entries: [(name: String, make: @MainActor () -> NSWindow)] {
            let generated = AskReplyResult.generated(model: "Qwen3.5-9B-4bit", mode: "Ask")
            return [
                ("ask-thread-answer", { thread(reply(answer, result: generated)) }),
                (
                    "ask-delete-immediately",
                    {
                        thread(
                            reply(answer, result: generated),
                            alert: .deleteChat(id: "chat", title: "Planning the next release"))
                    }
                ),
                (
                    "ask-thread-streaming",
                    {
                        thread(
                            reply(
                                Array(answer.prefix(1)), open: .bullet([.text("Send the deck to Jon on")]),
                                result: .working, line: "Looked in your dictations · 2 passages in 2 dictations"),
                            sendSlot: .stop)
                    }
                ),
                ("ask-thread-dates-other", { thread(reply(answer, result: generated, line: dateLine("other"))) }),
                ("ask-thread-dates-newest", { thread(reply(answer, result: generated, line: dateLine("newest"))) }),
                ("ask-thread-dates-weak", { thread(reply(answer, result: generated, line: dateLine("weak"))) }),
                (
                    "ask-thread-loading",
                    { thread(reply([], result: .working, line: "Loading Qwen3.5-9B-4bit…"), sendSlot: .stop) }
                ),
                (
                    "ask-thread-paused",
                    {
                        thread(
                            reply(Array(answer.prefix(1)), result: .working, line: "Paused while you dictate"),
                            sendSlot: .stop)
                    }
                ),
                (
                    "ask-thread-waiting-memory",
                    {
                        thread(
                            reply([], result: .working, line: "Waiting for memory · Qwen3.5-9B-4bit needs 12.0 GB"),
                            sendSlot: .stop)
                    }
                ),
                (
                    "ask-thread-use-smaller",
                    {
                        thread(
                            reply(
                                [],
                                result: .failed(
                                    "Not enough free memory for Qwen3.5-9B-4bit right now (12.0 GB needed, 4.0 GB free).",
                                    recovery: .useSmaller(model: "Qwen3.5-4B-4bit"))))
                    }
                ),
                (
                    "ask-thread-service-quit",
                    {
                        thread(
                            reply(
                                Array(answer.prefix(1)),
                                result: .failed(
                                    "The model service quit while answering. Your question is kept.",
                                    recovery: .retry)))
                    }
                ),
                (
                    "ask-thread-interrupted",
                    {
                        thread(
                            reply(
                                Array(answer.prefix(1)),
                                result: .interrupted("Halo quit while this was writing.", recovery: .retry)))
                    }
                ),
                (
                    "ask-thread-save-failed",
                    {
                        thread(
                            reply(
                                answer,
                                result: .failed(
                                    "Halo couldn’t save this reply. It’s still available while Halo is open.",
                                    recovery: .saveReply)))
                    }
                ),
                (
                    "ask-thread-too-long",
                    {
                        thread(
                            reply(
                                [],
                                result: .failed(
                                    "This message is too long for the model. Attach the long text as a file instead.",
                                    recovery: .attachAsFile)))
                    }
                ),
                ("ask-thread-forgotten", { thread(reply([], result: .forgotten)) }),
                ("ask-thread-stopped", { thread(reply(Array(answer.prefix(1)), result: .stopped)) }),
                (
                    "ask-thread-search-only",
                    {
                        thread(
                            reply(
                                [
                                    .paragraph([
                                        .text("No language model is installed, so here is what Halo found "),
                                        .anchor(1), .text("."),
                                    ])
                                ], result: .searchOnly))
                    }
                ),
                (
                    "ask-thread-downloading",
                    {
                        thread(
                            reply([], result: .working, line: "Answers when Qwen3.5-9B-4bit is ready"),
                            sendSlot: .stop)
                    }
                ),
                (
                    "ask-thread-queued-reply",
                    {
                        thread(
                            reply(
                                [], result: .working, line: "Waiting · starts after Release planning · #2",
                                canCancelWait: true), sendSlot: .stop)
                    }
                ),
                (
                    "ask-thread-queued-message",
                    {
                        thread(
                            reply(Array(answer.prefix(1)), result: .working), sendSlot: .stop,
                            queued: message("And remind me what Jon asked for in return.", queued: true))
                    }
                ),
                ("ask-thread-versions", { thread(reply(answer, result: generated, ordinal: 2, count: 2)) }),
                (
                    "ask-thread-editing",
                    {
                        thread(
                            reply(answer, result: generated), editing: true,
                            cards: [card(.pdf), card(.text)])
                    }
                ),
                ("ask-thread-cards", { thread(reply(answer, result: generated), cards: allCards) }),
                (
                    "ask-thread-web-sources",
                    {
                        thread(
                            reply(
                                answer, result: .generated(model: "Qwen3.5-9B-4bit", mode: "Ask with Web"),
                                web: [
                                    .init(
                                        title: "Release checklist template", provider: "SearXNG", host: "example.org"),
                                    .init(title: "Pricing slide examples", provider: "SearXNG", host: "example.com"),
                                ]))
                    }
                ),
                (
                    "ask-composer-web-query",
                    { thread(nil, text: "What should the checklist cover?", web: web(reviewing: false)) }
                ),
                (
                    "ask-composer-web-review",
                    { thread(nil, text: "What should the checklist cover?", web: web(reviewing: true)) }
                ),
                ("ask-thread-jump-to-latest", { thread(reply(answer, result: generated), jump: true) }),
                (
                    "ask-thread-history-hint",
                    {
                        thread(
                            reply(answer, result: generated), text: "What did Jon ask for?",
                            historyHint: "2 of 9 · this chat · Esc for draft")
                    }
                ),
                (
                    "ask-thread-increase-contrast",
                    { thread(reply(answer, result: generated), appearance: .init(increaseContrast: true)) }
                ),
                (
                    "ask-thread-reduce-transparency",
                    { thread(reply(answer, result: generated), appearance: .init(reduceTransparency: true)) }
                ),
                ("ask-composer-cards", { thread(nil, composerCards: allCards, text: "Compare these") }),
                ("ask-composer-drop-target", { thread(nil, dropTarget: true) }),
                ("ask-composer-dictation-listening", { thread(nil, mic: live(.listening(labeled: false))) }),
                ("ask-composer-dictation-writing", { thread(nil, mic: live(.writing(labeled: false))) }),
                (
                    "ask-composer-mic-permission",
                    {
                        thread(
                            nil,
                            micPopover: .init(
                                text: "Halo needs microphone access to dictate.", actionTitle: "Open Settings"))
                    }
                ),
                (
                    "ask-composer-mic-speech-model",
                    {
                        thread(
                            nil,
                            micPopover: .init(text: "Dictation needs a speech model.", actionTitle: "Open Models"))
                    }
                ),
                ("ask-composer-look-in-narrowed", { thread(nil, lookIn: narrowed) }),
                (
                    "ask-composer-width-360",
                    {
                        thread(
                            reply(answer, result: generated), sendSlot: .stop, composerCards: allCards,
                            queued: message("And the pricing slide?", queued: true), lookIn: narrowed, width: 360)
                    }
                ),
                (
                    "ask-composer-width-760",
                    {
                        thread(
                            reply(answer, result: generated), sendSlot: .stop, composerCards: allCards,
                            queued: message("And the pricing slide?", queued: true), lookIn: narrowed, width: 760)
                    }
                ),
                (
                    "ask-composer-no-model",
                    {
                        thread(
                            nil,
                            notice: .init(
                                tone: .info, text: "Answers need a language model. Halo can still search.",
                                actionTitle: "Get Model…"))
                    }
                ),
                ("ask-composer-increase-contrast", { thread(nil, appearance: .init(increaseContrast: true)) }),
                ("ask-composer-reduce-transparency", { thread(nil, appearance: .init(reduceTransparency: true)) }),
                ("ask-thread-two-turns", { thread(reply(answer, result: generated), earlier: true) }),
                ("ask-pasted-text-editor", { pastedEditor() }),
                ("ask-memory-wish", { memory("Remember that I like short answers") }),
                ("ask-memory-near-miss", { memory("Can you remember I'm vegetarian?") }),
                ("ask-memory-pasted", { memory("Remember that Jon leads the Harbor project", typed: 14) }),
                ("ask-memory-saved", { memory("Remember that Jon leads the Harbor project", saved: true) }),
                (
                    "ask-memory-replace",
                    {
                        memory(
                            "Remember that Jon sits on floor 4",
                            card: AskMemory.replaceCard("Jon sits on floor 3"))
                    }
                ),
                ("ask-memory-off", { memory("Remember that Jon leads the Harbor project", isOn: false) }),
                ("ask-memory-undone", { memory("Remember that Jon leads the Harbor project") }),
                ("ask-memory-refused", { memory("Remember that my PIN is 4821", spoken: true) }),
                ("ask-memory-health", { memory("Remember that Jon has diabetes") }),
                (
                    "ask-memory-offer",
                    {
                        memory(
                            "I moved to the Boston office in May, so use Eastern time",
                            offered: "I moved to the Boston office")
                    }
                ),
                ("ask-memory-editor", { memoryEditor(nil) }),
                (
                    "ask-memory-editor-health",
                    { memoryEditor(nil, MemoryRequest("Jon has diabetes", in: MemoryItem(.meeting, id: "fixture"))) }
                ),
                (
                    "ask-memory-editor-problem",
                    { memoryEditor(AskMemory.reason(StoreError.invalidText)) }
                ),
                ("ask-memory-delete", { memory("Remember that my PIN is 4821", spoken: true, deleting: true) }),
                (
                    "ask-memory-delete-more",
                    { memory("Remember that my PIN is 4821", spoken: true, deleting: true, also: alsoDeleted) }
                ),
                (
                    "ask-memory-not-sent",
                    {
                        thread(
                            nil, text: "Remember that my card is 4111 1111 1111 1111",
                            notice: .init(
                                text: AskMemory.notSent(.cardNumber) + " It is in Dictations.", actionTitle: "Delete"))
                    }
                ),
                (
                    "ask-memory-not-sent-delete",
                    {
                        thread(
                            nil, text: "Remember that my card is 4111 1111 1111 1111",
                            notice: .init(
                                text: "\(AskMemory.deletesDictation) \(alsoDeleted.line.text)", box: alsoDeleted.box,
                                actionTitle: "Delete"))
                    }
                ),
                (
                    "ask-citation-text-only",
                    { citation(.available(source: sources[1], words: words, recordingDuration: nil)) }
                ),
                (
                    "ask-citation-memory",
                    { citation(.available(source: memorySource, words: memoryWords, recordingDuration: nil)) }
                ),
                ("ask-citation-deleted", { citation(.deleted(number: 2)) }),
                ("ask-change-created", { thread(changed(madeNote, [created(.done)], generated: generated)) }),
                (
                    "ask-change-working",
                    {
                        let card = AskChangeCard(
                            id: "working", kind: .createdNote, sentence: "Creating a note", state: .working,
                            canOpen: false, canUndo: false)
                        return thread(changed(madeNote, [card], generated: .working), sendSlot: .stop)
                    }
                ),
                (
                    "ask-change-added-open",
                    {
                        var input = changed(addedLine, [added(.done)], generated: generated)
                        input.changesShown = ["added"]
                        return thread(input)
                    }
                ),
                (
                    "ask-change-several",
                    { thread(changed(bothLine, [created(.done), added(.done)], generated: generated)) }
                ),
                (
                    "ask-change-undid-some",
                    {
                        var undone = created(.undone)
                        undone.canUndo = false
                        undone.canOpen = false
                        var stuck = added(.done)
                        stuck.problem = AskSession.undoProblem
                        return thread(
                            changed(bothLine, [undone, stuck], note: "Undid 1 of 2.", generated: generated))
                    }
                ),
                (
                    "ask-change-undone-kept-edits",
                    {
                        var card = added(.undoneKeptEdits)
                        card.canUndo = false
                        return thread(changed(addedLine, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-deleted-note",
                    {
                        let card = AskChangeCard(
                            id: "gone", kind: .createdNote, sentence: "Created a note that was deleted", state: .done,
                            canOpen: false,
                            canUndo: false)
                        return thread(changed(madeNote, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-undone",
                    {
                        var card = created(.undone)
                        card.canUndo = false
                        card.canOpen = false
                        return thread(changed(madeNote, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-increase-contrast",
                    {
                        thread(
                            changed(bothLine, [created(.done), added(.done)], generated: generated),
                            appearance: .init(increaseContrast: true))
                    }
                ),
                (
                    "ask-change-width-360",
                    {
                        thread(
                            changed(bothLine, [created(.done), added(.done)], generated: generated), width: 360)
                    }
                ),
                ("ask-change-retry-question", { retryQuestion(changes: 2) }),
                (
                    "ask-change-waiting",
                    {
                        var input = changed(waitingLine, [waitingEdit()], generated: generated)
                        input.changesShown = ["waiting"]
                        return thread(input)
                    }
                ),
                (
                    "ask-change-waiting-bulk",
                    {
                        thread(
                            changed(
                                waitingLine,
                                [
                                    several(
                                        .trashed, "Halo wants to move 9 notes to Trash", names: oldNotes, count: 9,
                                        state: .waiting)
                                ], generated: generated))
                    }
                ),
                (
                    "ask-change-waiting-off",
                    {
                        var card = waitingEdit()
                        card.canDo = false
                        return thread(changed(waitingLine, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-stale",
                    {
                        let card = AskChangeCard(
                            id: "stale", kind: .editedNote, sentence: "Halo wanted to edit Harbor plan",
                            state: .changedSince, canOpen: true, canUndo: false)
                        return thread(changed(waitingLine, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-declined",
                    {
                        let card = several(
                            .trashed, "Halo wanted to move 9 notes to Trash", names: [], count: 9, state: .declined)
                        return thread(changed(waitingLine, [card], generated: generated))
                    }
                ),
                (
                    "ask-change-renamed",
                    {
                        let line = "Test plan is now called Harbor plan. The two notes that link to it follow."
                        return thread(
                            changed(
                                line, [single(.renamed, "Renamed Test plan to Harbor plan")], generated: generated))
                    }
                ),
                (
                    "ask-change-moved",
                    {
                        let moved = several(
                            .moved, "Moved 3 notes to Harbor work", names: Array(oldNotes.prefix(3)), count: 3,
                            state: .done)
                        let tagged = single(.tagged, "Tagged Harbor plan with #harbor and #lights")
                        return thread(
                            changed("I filed and tagged your harbor notes.", [moved, tagged], generated: generated))
                    }
                ),
                (
                    "ask-change-action-item",
                    {
                        thread(
                            changed(
                                "The deck is done.",
                                [single(.actionItem, "Marked Send the deck as done", canOpen: true)],
                                generated: generated))
                    }
                ),
                (
                    "ask-change-person",
                    {
                        thread(
                            changed(
                                "Jon is in People now.", [single(.person, "Added Jon Bell at Harbor Labs")],
                                generated: generated))
                    }
                ),
                (
                    "ask-change-word",
                    {
                        thread(
                            changed(
                                "The next dictation spells it that way.",
                                [
                                    single(
                                        .word, "Added Kestrel to your dictionary, heard as Castrol", canOpen: false)
                                ], generated: generated))
                    }
                ),
                (
                    "ask-change-snippet-waiting",
                    {
                        let card = AskChangeCard(
                            id: "snippet", kind: .snippet, sentence: "Halo wants to add the snippet my address",
                            difference: [DiffLine(.added, "12 Harbor Street"), DiffLine(.added, "Second floor")],
                            state: .waiting, canOpen: false, canUndo: false)
                        var input = changed(waitingLine, [card], generated: generated)
                        input.changesShown = ["snippet"]
                        return thread(input)
                    }
                ),
                ("ask-all-chats-states", { allChats() }),
                ("quick-ask-empty", { quickAsk(chat: false, placeholder: nil) }),
                (
                    "quick-ask-first-summons",
                    { quickAsk(chat: false, placeholder: "Ask Halo. Esc hides this and keeps your draft.") }
                ),
                ("quick-ask-after-first-send", { quickAsk(chat: true, placeholder: nil) }),
                (
                    "quick-ask-writing",
                    {
                        quickAsk(
                            chat: true, placeholder: nil,
                            reply: reply(Array(answer.prefix(1)), result: .working), sendSlot: .stop)
                    }
                ),
                (
                    "quick-ask-change",
                    {
                        quickAsk(
                            chat: true, placeholder: nil,
                            reply: changed(
                                "I put the harbor plan in a new note.", [created(.done)],
                                generated: generated))
                    }
                ),
                (
                    "quick-ask-change-waiting",
                    {
                        quickAsk(
                            chat: true, placeholder: nil,
                            reply: changed(waitingLine, [waitingEdit()], generated: generated))
                    }
                ),
                (
                    "quick-ask-memory",
                    { memory("Remember that Jon leads the Harbor project", saved: true, inQuickAsk: true) }
                ),
                (
                    // Every card on the panel: an attachment above the bubble, cited items and web results.
                    "quick-ask-cards",
                    {
                        quickAsk(
                            chat: true, placeholder: nil,
                            reply: reply(
                                answer, result: .generated(model: "Qwen3.5-9B-4bit", mode: "Ask with Web"),
                                web: [
                                    .init(
                                        title: "Release checklist template", provider: "SearXNG", host: "example.org")
                                ]), height: 720, ownerCards: [card(.pdf), card(.image)])
                    }
                ),
                ("quick-ask-at-cap", { quickAsk(chat: true, placeholder: nil, cards: allCards, height: 720) }),
                ("quick-ask-width-360", { quickAsk(chat: true, placeholder: nil, width: 360) }),
                (
                    "quick-ask-increase-contrast",
                    { quickAsk(chat: true, placeholder: nil, appearance: .init(increaseContrast: true)) }
                ),
            ]
        }

        // MARK: Builders

        private static let madeNote = "I made a note with the harbor plan so you can find it later."
        private static let addedLine = "I added today's dock times to Harbor plan."
        private static let bothLine = "I made a note for the lights and added the dock times to Harbor plan."

        /// A reply whose answer changed the library, with its cards (add-agent-tools D14).
        private static func changed(
            _ text: String, _ cards: [AskChangeCard], note: String? = nil, generated: AskReplyResult
        ) -> AskReplyInput {
            var input = reply(
                generated == .working ? [] : [.paragraph([.text(text)])],
                open: generated == .working ? .paragraph([.text("I made a note")]) : nil, result: generated,
                line: "Looked in your notes · 2 passages in 1 note")
            input.sources = []
            input.changes = cards
            input.changesNote = note
            return input
        }

        private static func created(_ state: AskChangeCard.State) -> AskChangeCard {
            AskChangeCard(
                id: "created", kind: .createdNote, sentence: "Created Harbor lights in Harbor work",
                difference: [
                    DiffLine(.added, "# Harbor lights"), DiffLine(.added, "Order the dock lamps by Friday."),
                ], state: state, canOpen: state != .working, canUndo: state == .done)
        }

        private static func added(_ state: AskChangeCard.State) -> AskChangeCard {
            AskChangeCard(
                id: "added", kind: .addedToNote, sentence: "Added to Harbor plan",
                difference: [
                    DiffLine(.unchanged, "## Dock times"), DiffLine(.unchanged, "Monday 7:00"),
                    DiffLine(.added, "Wednesday 6:30, the ferry moved"),
                ], state: state, canOpen: true, canUndo: state == .done)
        }

        private static let waitingLine = "I read the call first, so this waits for you."
        private static let oldNotes = [
            "Harbor plan", "Harbor lights", "Dock times", "Ferry list", "Paint colors", "Old budget", "Crane hours",
            "Tide table", "Pier photos",
        ]

        private static func waitingEdit() -> AskChangeCard {
            AskChangeCard(
                id: "waiting", kind: .editedNote, sentence: "Halo wants to edit Harbor plan",
                difference: [
                    DiffLine(.unchanged, "## Dock times"), DiffLine(.removed, "Monday 7:00"),
                    DiffLine(.added, "Wednesday 6:30"),
                ], state: .waiting, canOpen: true, canUndo: false)
        }

        private static func single(_ kind: AskChangeCard.Kind, _ sentence: String, canOpen: Bool = true)
            -> AskChangeCard
        {
            AskChangeCard(id: sentence, kind: kind, sentence: sentence, state: .done, canOpen: canOpen, canUndo: true)
        }

        private static func several(
            _ kind: AskChangeCard.Kind, _ sentence: String, names: [String], count: Int, state: AskChangeCard.State
        ) -> AskChangeCard {
            AskChangeCard(
                id: sentence, kind: kind, sentence: sentence, names: names, count: count, state: state, canOpen: false,
                canUndo: state == .done)
        }

        /// The Retry question as its alert draws it, in the alert's own window.
        private static func retryQuestion(changes: Int) -> NSWindow {
            let alert = AskRetryQuestion.makeAlert(changes: changes)
            alert.layout()
            return alert.window
        }

        private static var words: AskCitationWords {
            .init(before: "Before the call, ", cited: "Send it Thursday evening.", after: " Jon agreed.")
        }

        private static var narrowed: AskComposerState.LookIn {
            .init(
                label: "Dictations", fullLabel: "Dictations and Chats", symbol: "waveform", narrowed: true,
                menu: LookInMenuInput(sections: [
                    [.init(id: "everything", label: "Everything", checked: false)],
                    [
                        .init(id: "dictations", label: "Dictations", checked: true),
                        .init(id: "chats", label: "Chats", checked: true),
                    ],
                ]))
        }

        private static var everything: AskComposerState.LookIn {
            .init(label: "Everything", symbol: "square.stack", narrowed: false, menu: LookInMenuInput(sections: []))
        }

        private enum CardKind { case image, pdf, text, pasted }

        private static var allCards: [AskCardInput] { [card(.image), card(.pdf), card(.text), card(.pasted)] }

        private static func card(_ kind: CardKind) -> AskCardInput {
            switch kind {
            case .image:
                AskCardInput(
                    id: "image", kind: .image, name: "Whiteboard.png", typeName: "Image", symbol: "photo",
                    thumbnail: thumbnail(lines: 0))
            case .pdf:
                AskCardInput(
                    id: "pdf", kind: .file, name: "Release deck.pdf", typeName: "PDF", detail: "14 pages",
                    thumbnail: thumbnail(lines: 6))
            case .text:
                AskCardInput(
                    id: "text", kind: .file, name: "Pricing notes.md", typeName: "Markdown", detail: "11 lines",
                    thumbnail: thumbnail(lines: 4))
            case .pasted:
                AskCardInput(
                    id: "pasted", kind: .pasted, name: "Pasted text", typeName: "Text",
                    firstLine: "Jon asked for the pricing slide first", wordCount: 412)
            }
        }

        /// A page drawn at runtime from tokens: a sheet with text lines, or a simple picture when `lines` is 0.
        private static func thumbnail(lines: Int) -> NSImage {
            NSImage(size: NSSize(width: 96, height: 96), flipped: true) { rect in
                (lines == 0 ? HaloTokens.Color.ink3 : HaloTokens.Color.surface).nsColor.setFill()
                rect.fill()
                if lines == 0 {
                    HaloTokens.Color.ink2.nsColor.setFill()
                    NSBezierPath(ovalIn: NSRect(x: 18, y: 20, width: 34, height: 34)).fill()
                    HaloTokens.Color.sunken.nsColor.setFill()
                    NSRect(x: 0, y: 64, width: 96, height: 32).fill()
                } else {
                    HaloTokens.Color.rule.nsColor.setFill()
                    for line in 0..<lines {
                        NSRect(x: 12, y: 14 + CGFloat(line) * 12, width: line % 2 == 0 ? 72 : 56, height: 5).fill()
                    }
                }
                return true
            }
        }

        private static func live(_ kind: FloatingBarKind) -> AskComposerState.Mic {
            let model = FloatingBarModel(kind: kind, reduceMotion: true)
            return .live(model, timer: "00:07", value: model.accessibilityLabel)
        }

        private static func message(_ text: String = question, queued: Bool = false, cards: [AskCardInput] = [])
            -> AskMessageInput
        {
            AskMessageInput(
                text: text, cards: cards, lookIn: everything, time: "2:02 PM", sentTooltip: "Sent at 2:02 PM",
                queued: queued)
        }

        private static func reply(
            _ completed: [AskBlockInput], open: AskBlockInput? = nil, result: AskReplyResult,
            line: String = "Looked in your dictations · 2 passages in 2 dictations", ordinal: Int = 1,
            count: Int = 1, canCancelWait: Bool = false, web: [AskWebSourceInput] = []
        ) -> AskReplyInput {
            AskReplyInput(
                versionID: "fixture-\(ordinal)", completed: completed, open: open,
                sources: completed.isEmpty ? [] : sources, result: result, workLine: line, evidence: [],
                time: "2:03 PM", timeTooltip: "Finished at 2:03 PM, took 6.2 s", spokenText: "Halo",
                spokenValue: line, last: true, readAloudAvailable: result != .working, ordinal: ordinal, count: count,
                retryAvailable: (result.notice == nil || result == .forgotten) && result != .working,
                copyAvailable: !completed.isEmpty,
                branchAvailable: true, canCancelWait: canCancelWait, webSources: web)
        }

        /// The longest line Ask writes for `outcome`, the way a stored reply spells it: every kind, and days it names.
        private static func dateLine(_ outcome: String) -> String {
            AskPassages.evidenceLine(
                kinds: AskScope.Kind.allCases, passages: 12, items: 12,
                dates: AskSearchedDates(
                    stored: (outcome == "newest" ? "/" : "2026-03-08/2026-03-12") + "/" + outcome),
                calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        }

        private static func older(_ reply: AskReplyInput) -> AskReplyInput {
            var copy = reply
            copy.last = false
            copy.completed = [.paragraph([.text("Jon owns the pricing slide "), .anchor(2), .text(".")])]
            return copy
        }

        private static func composerState(
            host: AskComposerState.Host = .main, text: String = "", sendSlot: AskComposerState.SendSlot,
            cards: [AskCardInput], lookIn: AskComposerState.LookIn?, mic: AskComposerState.Mic,
            micPopover: AskComposerState.MicPopover?, dropTarget: Bool, historyHint: String?,
            notice: AskComposerState.Notice?, appearance: AskAppearance, placeholder: String? = nil,
            openInHalo: Bool = false, web: AskComposerState.Web? = nil
        ) -> AskComposerState {
            AskComposerState(
                host: host, placeholder: placeholder ?? "Ask anything",
                shortPlaceholder: "Ask anything", notice: notice, cards: cards, lookIn: lookIn ?? everything,
                model: .init(
                    label: "Qwen3.5 9B", family: "Qwen3.5", tooltip: "Model (⇧⌘M)",
                    items: [.init(id: "9b", title: "Qwen3.5-9B-4bit", checked: true)]),
                sendSlot: sendSlot, canSend: !text.isEmpty || !cards.isEmpty, mic: mic,
                micTooltip: "Click or hold Fn to dictate", micPopover: micPopover, isDropTarget: dropTarget,
                historyHint: historyHint, historyHintTooltip: historyHint.map { _ in "From “Release planning”" },
                showsOpenInHalo: openInHalo, appearance: appearance, web: web ?? webNotSetUp)
        }

        /// What a new library shows: no provider chosen, so the globe opens the setup (D27).
        private static let webNotSetUp = AskComposerState.Web(
            enabled: false, expanded: false, review: nil, canReview: false, invalidQuery: false, needsSetup: true)

        /// The Web panel open on an empty public query, and on the exact query and recipient to approve.
        private static func web(reviewing: Bool) -> AskComposerState.Web {
            .init(
                enabled: true, expanded: true,
                review: reviewing
                    ? .init(
                        provider: "SearXNG", endpoint: URL(string: "https://search.example.org/search")!,
                        query: "release checklist template") : nil,
                canReview: true, invalidQuery: false)
        }

        private static func ownerRow(_ message: AskMessageInput, editing: Bool = false, appearance: AskAppearance)
            -> some View
        {
            AskMessageRow(
                message: message, editing: editing ? .constant(message.text) : nil, canSend: true,
                appearance: appearance, cards: AskCardActions(), toggleLookIn: { _ in nil }, perform: { _ in })
        }

        /// The reply, with its memory card under it inside the same row and gap, as `AskViewInputs` draws it.
        private static func replyRow(_ reply: AskReplyInput, appearance: AskAppearance, memory: AskMemoryCard? = nil)
            -> some View
        {
            VStack(alignment: .leading, spacing: HaloTokens.Spacing.md) {
                AskReplyView(
                    reply: reply, appearance: appearance, recover: { _ in }, perform: { _ in }, selectVersion: { _ in },
                    citation: { _, _ in })
                if let memory {
                    AskMemoryCardView(
                        card: memory, appearance: appearance, choose: { _ in }, tick: { _ in }, perform: { _ in })
                }
            }
        }

        private static var alsoDeleted: AskMemory.AlsoDeleted {
            .init(
                extra: DeletionExtra(load: { nil }, keep: { true }),
                line: .init(
                    text: "2 memories came only from that dictation, and 1 answer used them.", box: "Delete them too"))
        }

        /// A request to remember with the reply and the card that Ask shows for it (add-agent-memory D4). `typed` is how
        /// much of it the owner typed, and the rest was pasted.
        private static func memory(
            _ text: String, typed: Int? = nil, saved: Bool = false, spoken: Bool = false, deleting: Bool = false,
            also: AskMemory.AlsoDeleted? = nil, isOn: Bool = true, card: AskMemoryCard? = nil,
            offered: String? = nil, inQuickAsk: Bool = false
        )
            -> NSWindow
        {
            let origins = [AskInputSpan(0..<(typed ?? text.utf16.count), .typed)]
            var version = AskVersion(
                turnID: "fixture", ordinal: 1, text: text, origins: origins, sentAt: .distantPast,
                lookIn: AskScope(shipped: []))
            let message = AskInput(text, origins: origins)
            let offer = offered.flatMap { try? AgentRememberOffer.read($0, in: message) }
            guard let plan = offer?.plan(in: message) ?? AskMemory.plan(for: version) else { return thread(nil) }
            let line =
                switch plan {
                case .save: isOn ? AskMemory.savedLine(.fact) : AskMemory.isOff
                case .card: AskMemory.needsSave
                case .refuse: AskMemory.refused
                }
            version.reply = AskReply(text: line, state: .done, startedAt: .distantPast)
            let answer =
                plan.isWholeMessage
                ? reply([.paragraph([.text(line)])], result: .noModel, line: "No model was used")
                : reply(
                    [
                        .paragraph([
                            .text(
                                offered == nil
                                    ? "I can't save that myself. Choose Save below to keep it."
                                    : "Your next meeting with Jon is at 3:00 PM Eastern time.")
                        ])
                    ],
                    result: AskReplyResult.generated(model: "Qwen3.5-9B-4bit", mode: "Ask"))
            var shown = answer
            shown.sources = []
            let memory =
                card
                ?? AskMemory.card(
                    for: version, plan: plan,
                    saved: saved ? AskSavedMemory(memoryID: "fixture", kind: .fact, undo: "fixture") : nil,
                    isInDictations: spoken, choice: .init(isDeleting: deleting, alsoDeleted: also), isLast: true,
                    isOn: isOn,
                    canOpen: true,
                    canEdit: true)
            if inQuickAsk { return quickAsk(chat: true, placeholder: nil, reply: shown, memory: memory, asked: text) }
            return thread(shown, asked: text, memory: memory)
        }

        /// The Ask section with one turn (or the landing composer alone when `reply` is nil), the composer docked.
        private static func thread(
            _ reply: AskReplyInput?, sendSlot: AskComposerState.SendSlot = .send, editing: Bool = false,
            cards: [AskCardInput] = [], composerCards: [AskCardInput] = [], queued: AskMessageInput? = nil,
            jump: Bool = false, text: String = "", historyHint: String? = nil,
            appearance: AskAppearance = .init(), dropTarget: Bool = false, mic: AskComposerState.Mic = .idle,
            micPopover: AskComposerState.MicPopover? = nil, lookIn: AskComposerState.LookIn? = nil,
            notice: AskComposerState.Notice? = nil, width: CGFloat? = nil, earlier: Bool = false,
            web: AskComposerState.Web? = nil, alert: LibraryAlert? = nil, asked: String? = nil,
            memory: AskMemoryCard? = nil
        ) -> NSWindow {
            var state = LibraryWindowState(registry: .shipping, ownedSections: [.ask])
            state.select(.section(.ask))
            state.alert = alert
            let composer = composerState(
                text: text, sendSlot: sendSlot, cards: composerCards, lookIn: lookIn, mic: mic,
                micPopover: micPopover, dropTarget: dropTarget, historyHint: historyHint, notice: notice,
                appearance: appearance, web: web)
            let content = ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
                        if let reply, earlier {
                            // An older turn: its actions show only on hover or focus, never at rest.
                            ownerRow(message("Who owns the pricing slide?"), appearance: appearance)
                            replyRow(older(reply), appearance: appearance)
                        }
                        if let reply {
                            ownerRow(message(asked ?? question, cards: cards), editing: editing, appearance: appearance)
                            replyRow(reply, appearance: appearance, memory: memory)
                            if let queued { ownerRow(queued, appearance: appearance) }
                        }
                    }
                    .frame(maxWidth: HaloTokens.Layout.readingMeasure)
                    .padding(HaloTokens.Layout.contentInset)
                    .padding(.bottom, 200)
                    .frame(maxWidth: .infinity)
                }
                VStack(spacing: HaloTokens.Spacing.sm) {
                    if jump { AskJumpToLatest(jump: {}) }
                    AskComposerView(
                        text: .constant(text), state: composer, actions: AskComposerActions(),
                        isLongPaste: { _ in false }
                    )
                    // As in AskOwnerView: ground from the composer's middle to the window's bottom edge.
                    .background {
                        VStack(spacing: 0) {
                            Color.clear
                            HaloTokens.Color.ground.color
                        }
                        .padding(.bottom, -HaloTokens.Layout.contentInset)
                    }
                }
                .frame(maxWidth: min(width ?? HaloTokens.Layout.readingMeasure, HaloTokens.Layout.readingMeasure))
                .padding(HaloTokens.Layout.contentInset)
            }
            .background(HaloTokens.Color.ground.color.ignoresSafeArea())
            let window = MainWindowController.makeWindow(
                state: state,
                ownerView: { item in item == .section(.ask) ? AnyView(content) : nil })
            if let width {
                var frame = window.frame
                frame.size.width = width + 260
                window.setFrame(frame, display: false)
            }
            return window
        }

        private static func quickAsk(
            chat: Bool, placeholder: String?, reply: AskReplyInput? = nil,
            sendSlot: AskComposerState.SendSlot = .send, cards: [AskCardInput] = [], height: CGFloat? = nil,
            width: CGFloat = HaloTokens.Layout.quickAskWidth, appearance: AskAppearance = .init(),
            memory: AskMemoryCard? = nil, asked: String? = nil, ownerCards: [AskCardInput] = []
        ) -> NSWindow {
            let composer = composerState(
                host: .quickAsk, sendSlot: sendSlot, cards: cards, lookIn: nil, mic: .idle, micPopover: nil,
                dropTarget: false, historyHint: nil, notice: nil, appearance: appearance, placeholder: placeholder,
                openInHalo: !chat)
            let body = VStack(spacing: 0) {
                if chat {
                    QuickAskHeader(
                        title: "Release planning", canNewChat: true, close: {}, openInHalo: {}, newChat: {})
                    ScrollView {
                        VStack(alignment: .leading, spacing: HaloTokens.Layout.sectionGap) {
                            ownerRow(message(asked ?? question, cards: ownerCards), appearance: appearance)
                            replyRow(
                                reply
                                    ?? Self.reply(
                                        [
                                            .paragraph([
                                                .text("Here is what Halo found in your dictations "), .anchor(1),
                                                .text("."),
                                            ])
                                        ], result: .searchOnly), appearance: appearance, memory: memory)
                        }
                        .padding(HaloTokens.Spacing.lg)
                    }
                }
                AskComposerView(
                    text: .constant(""), state: composer, actions: AskComposerActions(), isLongPaste: { _ in false }
                )
                .padding(HaloTokens.Spacing.lg)
            }
            .frame(width: width)
            .environment(\.askCardOnPanel, true)
            .background(
                RoundedRectangle(cornerRadius: HaloTokens.Radius.bubble, style: .continuous)
                    .fill(HaloTokens.Color.surface.color))
            let panel = QuickAskPanel()
            let host = NSHostingView(rootView: body)
            panel.contentView = host
            let fitting = host.fittingSize
            panel.setContentSize(
                NSSize(width: width, height: height ?? (chat ? max(fitting.height, 420) : fitting.height)))
            return panel
        }

        private static func citation(_ input: AskCitationInput) -> NSWindow {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 150), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = NSHostingView(
                rootView: AskCitationPopover(input: input, play: {}, openInHalo: {}, dismiss: {})
                    .background(HaloTokens.Color.ground.color.ignoresSafeArea()))
            return window
        }

        private static let memoryWords = AskCitationWords(cited: "Jon leads the Harbor project")
        private static let memorySource = AskSourceInput(
            id: 1, sourceID: "memory", title: "You told Halo on November 12, 2026", symbol: "brain", time: "",
            excerpt: memoryWords.cited)

        private static func memoryEditor(
            _ problem: String?,
            _ request: MemoryRequest = MemoryRequest(
                "Jon leads the Harbor project", in: MemoryItem(.note, id: "fixture"))
        ) -> NSWindow {
            let sheet = NSHostingView(
                rootView: MemoryEditorSheet(
                    input: request.input, caption: request.caption, reason: request.why,
                    step: problem.map(MemorySaveStep.problem), save: { _, _ in .saved }, close: {}))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: sheet.fittingSize), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Remember"
            window.contentView = sheet
            return window
        }

        private static func pastedEditor() -> NSWindow {
            let text = Array(repeating: "Jon asked for the pricing slide first, then the timeline.", count: 24)
                .joined(separator: " ")
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 480), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Pasted text"
            window.contentView = NSHostingView(
                rootView: PastedTextEditor(
                    state: .init(text: text), actions: .init(done: { _, _ in }, cancel: {}, remove: {})
                ).background(HaloTokens.Color.ground.color.ignoresSafeArea()))
            return window
        }

        private static func allChats() -> NSWindow {
            var state = LibraryWindowState(registry: .shipping, ownedSections: [.ask])
            state.select(.section(.ask))
            state.open(.askChatList)
            let chats: [AskChatRowInput] = [
                .init(
                    id: "1", title: "Release planning", updatedAt: now,
                    state: .writing(since: now.addingTimeInterval(-42))),
                .init(
                    id: "2", title: "Summarize the greenhouse plan", updatedAt: now.addingTimeInterval(-60),
                    state: .waiting),
                .init(
                    id: "3", title: "What changed in the planting schedule?", updatedAt: now.addingTimeInterval(-600),
                    state: .queued(position: 2, predecessor: "Release planning")),
                .init(
                    id: "4", title: "Find my notes about pruning", updatedAt: now.addingTimeInterval(-3_600),
                    state: .unread),
                .init(
                    id: "5", title: "When did we discuss the irrigation plan?",
                    updatedAt: now.addingTimeInterval(-90_000)),
            ]
            return MainWindowController.makeWindow(
                state: state,
                ownerView: { item in
                    guard item == .section(.ask) else { return nil }
                    return AnyView(
                        AskChatListView(
                            chats: chats, now: now, ticks: false, open: { _ in }, rename: { _ in },
                            moveToTrash: { _ in })
                    )
                })
        }

        /// Ask's working ring beside the closed notch (add-ask D22): the housing and the ring wing, as
        /// `AskRingPresenter` places it.
        static func ringWindow(count: Int, writing: Bool) -> NSWindow {
            let housing = CGSize(width: 180, height: 32)
            let ring = AskWorkingRing(count: count, writing: writing, reduceMotion: true)
            let row = HStack(spacing: 0) {
                Rectangle().fill(HaloTokens.Color.islandHull.color)
                    .frame(width: housing.width, height: housing.height)
                ring.padding(.horizontal, HaloTokens.Spacing.sm)
                    .frame(height: housing.height)
                    .background(
                        UnevenRoundedRectangle(bottomTrailingRadius: HaloTokens.Radius.md)
                            .fill(HaloTokens.Color.islandHull.color))
            }
            let size = CGSize(width: housing.width + 48, height: housing.height)
            let host = NSHostingView(rootView: row.frame(width: size.width, height: size.height))
            host.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: size.width + 80, height: size.height + 80),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Halo"
            // The ground follows the window's appearance; the notch wing stays dark.
            let container = NSView()
            let ground = NSHostingView(rootView: HaloTokens.Color.ground.color)
            for view in [ground, host] as [NSView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                container.addSubview(view)
            }
            NSLayoutConstraint.activate([
                ground.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                ground.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                ground.topAnchor.constraint(equalTo: container.topAnchor),
                ground.bottomAnchor.constraint(equalTo: container.bottomAnchor),
                host.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                host.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                host.widthAnchor.constraint(equalToConstant: size.width),
                host.heightAnchor.constraint(equalToConstant: size.height),
            ])
            window.contentView = container
            return window
        }
    }
#endif
