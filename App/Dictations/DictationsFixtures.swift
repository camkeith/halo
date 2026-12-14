#if DEBUG
    import AppKit
    import HaloCore
    import HaloPlatform
    import HaloUI
    import SwiftUI

    /// Fixed Dictations windows for `make snapshots` (add-dictation-history D11): each state comes from fixed inputs
    /// passed through `DictationsViewState.build`, with no store and no-op actions, shown in the library's main
    /// window on Dictations through the owner seam (add-library-views D18): the list as the section root, a sample
    /// about one dictation with its detail pushed, and the library's search results, which replace the root while a
    /// query is active. The text is invented sample prose, never user data.
    @MainActor enum DictationsFixtures {
        enum Sample {
            case empty, historyOff, historyOffRecovered, locked, outOfSpace, loading, unavailable, list, detail
            case detailCleaned
            case playing
            case recovered, untranscribed, audioExpired, audioUnreadable, retrying, retryFailed, searchResults
            case noMatches
            /// Personalization (add-personalization D19).
            case replacements, changes, replacementPopover, clipboardMissing, correct, learned, corrected
        }

        /// The window around `sample`; List draws the library's table of the same dictations. `deleting` opens the
        /// Delete confirmation of the list's first dictation, or of the shown detail.
        static func window(
            _ sample: Sample, mode: LibraryViewMode = .timeline, deleting: Bool = false
        ) -> NSWindow {
            var state = windowState(sample)
            state.modes[.dictations] = mode
            let shown = Self.state(sample)
            let listDeletes = deleting && state.path.isEmpty ? shown.sections.first?.rows.first?.id : nil
            let window = LibraryFixtures.window(
                state, ownerView: LibraryOwnerViews.fixed(shown, deleting: listDeletes))
            switch sample {
            case .changes: openDetail(window) { $0.changesExpanded = true }
            case .replacementPopover: openDetail(window) { $0.showReplacement(ordinal: 1) }
            case .clipboardMissing: openDetail(window) { $0.showReplacement(ordinal: 1) }
            case .correct: openDetail(window) { $0.correcting = true }
            default: if deleting, !state.path.isEmpty { openDetail(window) { $0.confirmingDelete = true } }
            }
            return window
        }

        /// Opens part of the detail once the window has laid it out (a popover needs the words on screen).
        private static func openDetail(
            _ window: NSWindow, _ open: @escaping @MainActor (DictationDetailScrollView) -> Void
        ) {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                guard let content = window.contentView, let detail = detailView(in: content) else { return }
                open(detail)
            }
        }

        private static func detailView(in view: NSView) -> DictationDetailScrollView? {
            if let detail = view as? DictationDetailScrollView { return detail }
            return view.subviews.lazy.compactMap { detailView(in: $0) }.first
        }

        /// The library window around a sample: on Dictations, its detail pushed when the sample is about one
        /// dictation, the load state the section is in, or the library's search for the two search samples.
        static func windowState(_ sample: Sample) -> LibraryWindowState {
            switch sample {
            case .searchResults: return searching("call")
            case .noMatches: return searching("passport")
            default: break
            }
            let state = state(sample)
            var window = LibraryFixtures.shipped(.section(.dictations))
            window.ownedSections = LibraryOwnerViews.sections
            // The library holds what the list shows, and the list reports its rows, as the live window does.
            window.snapshot = LibrarySnapshot(dictations: libraryItems(listed(sample)))
            window.ownerRowDates = [.dictations: state.sections.flatMap { $0.rows.map(\.createdAt) }]
            window.fixedNow = clock.now
            window.calendar.timeZone = timeZone
            switch sample {
            case .loading: window.load = .loading
            case .locked: window.load = .unavailable
            case .outOfSpace:
                window.load = .unavailable
                window.outOfSpace = true
            case .detail, .detailCleaned, .playing, .recovered, .untranscribed, .audioExpired, .audioUnreadable,
                .retrying, .retryFailed, .replacements, .changes, .replacementPopover, .clipboardMissing, .correct,
                .learned, .corrected:
                if let id = state.detail?.id { window.path = [.item(.dictation, id)] }
            case .empty, .historyOff, .historyOffRecovered, .unavailable, .list, .searchResults, .noMatches: break
            }
            return window
        }

        /// The library's results for `text` on Dictations, over the owned list.
        private static func searching(_ text: String) -> LibraryWindowState {
            var window = LibraryFixtures.searching(text, destination: .section(.dictations))
            window.ownedSections = LibraryOwnerViews.sections
            return window
        }

        /// Home with the same sample dictations, as the live window lists them.
        static func homeWindow() -> NSWindow {
            var window = LibraryFixtures.shipped()
            window.snapshot = LibrarySnapshot(dictations: libraryItems(items))
            window.fixedNow = clock.now
            window.calendar.timeZone = timeZone
            return LibraryFixtures.window(window)
        }

        /// The dictations a sample's list shows: none in the empty, history-off, locked and loading states, only the
        /// recovered one while history is off.
        static func listed(_ sample: Sample) -> [DictationDetailInput] {
            switch sample {
            case .empty, .historyOff, .locked, .outOfSpace, .loading, .unavailable: []
            case .historyOffRecovered: [recoveredItem]
            case .replacements, .changes, .replacementPopover, .correct: [personalized] + items
            case .clipboardMissing: [clipboardItem] + items
            case .learned: [learnedItem] + items
            case .corrected: [correctedItem] + items
            default: items
            }
        }

        /// Dictations as library rows: each preview, or "Audio only" before it is transcribed, with the fineness the
        /// list shows.
        private static func libraryItems(_ items: [DictationDetailInput]) -> [HaloUI.LibraryItem] {
            items.map { item in
                HaloUI.LibraryItem(
                    id: item.id, title: "Dictation", createdAt: item.createdAt, kind: .dictation,
                    preview: item.status == .done ? item.shownText : DictationsCopy.audioOnly,
                    hasCopyText: !item.shownText.isEmpty, appName: item.appName,
                    audioMilliseconds: item.audioMilliseconds, status: item.status,
                    outcome: item.outcome, recovered: item.recovered, fineness: item.fineness)
            }
        }

        /// The fineness popover's content on its own, since a popover is a separate window that opens on a click.
        static func finenessPopoverWindow() -> NSWindow {
            let lines = state(.detailCleaned).detail?.finenessPopover ?? []
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
            window.title = "Halo"
            window.contentView = NSHostingView(
                rootView: ZStack {
                    HaloTokens.Color.ground.color.ignoresSafeArea()
                    DictationFinenessPopover(lines: lines)
                })
            return window
        }

        // MARK: States

        static func state(_ sample: Sample) -> DictationsViewState {
            switch sample {
            case .empty: build(rows: [], selection: nil)
            case .historyOff: build(rows: [], selection: nil, availability: .historyOff)
            case .historyOffRecovered:
                build(rows: [row(recoveredItem)], selection: recoveredItem.id, availability: .historyOff)
            case .locked: build(rows: [], selection: nil, availability: .libraryLocked)
            case .outOfSpace: build(rows: [], selection: nil, availability: .libraryOutOfSpace)
            case .loading: build(rows: [], selection: nil, availability: .loading)
            case .unavailable: build(rows: [], selection: nil, availability: .unavailable)
            case .list, .searchResults, .noMatches: build(selection: notes.id)
            case .detail: build(selection: mail.id)
            case .detailCleaned: build(selection: cleaned.id)
            case .playing:
                build(selection: mail.id) { input in
                    input.engine = SpeechEngineID.parakeetV2.displayName
                    input.previousEngine = SpeechEngineID.ultra.displayName
                    input.retryEngines = [option(.ultra), option(.appleSpeech)]
                    input.isPlaying = true
                    input.playbackPosition = 14.2
                }
            case .recovered: build(selection: recoveredItem.id)
            case .untranscribed: build(selection: untranscribed.id)
            case .audioExpired:
                build(selection: messages.id) { $0.audio = .deleted }
            case .audioUnreadable:
                build(selection: untranscribed.id) { $0.audio = .unreadable }
            case .retrying:
                build(selection: mail.id) { $0.transcription = .running }
            case .retryFailed:
                build(selection: mail.id) { $0.transcription = .failed(engine: SpeechEngineID.parakeetV2.displayName) }
            case .replacements, .changes, .replacementPopover, .correct: personal(personalized)
            case .clipboardMissing: personal(clipboardItem)
            case .learned: personal(learnedItem)
            case .corrected: personal(correctedItem)
            }
        }

        /// The list with a personalized dictation on top, selected.
        private static func personal(_ detail: DictationDetailInput) -> DictationsViewState {
            DictationsViewState.build(
                rows: ([detail] + items).map(row), selection: detail.id, detail: detail, chord: "Fn",
                keepWindow: "30 days", clock: clock)
        }

        private static func build(
            rows: [DictationRowInput]? = nil, selection: String?, availability: DictationsAvailability = .ready,
            change: (inout DictationDetailInput) -> Void = { _ in }
        ) -> DictationsViewState {
            var detail = items.first { $0.id == selection }
            if detail != nil { change(&detail!) }
            var rows = rows ?? items.map(row)
            if let detail, let index = rows.firstIndex(where: { $0.id == detail.id }) {
                rows[index] = row(detail)
            }
            return DictationsViewState.build(
                rows: rows, selection: selection, detail: detail, availability: availability,
                chord: "Fn", keepWindow: "30 days", clock: clock)
        }

        /// A row from the same fixed values as its detail, so list and detail agree.
        private static func row(_ item: DictationDetailInput) -> DictationRowInput {
            let differs = item.cleanedText != item.rawText
            return DictationRowInput(
                id: item.id, createdAt: item.createdAt, preview: item.status == .done ? item.shownText : "",
                appName: item.appName, audioMilliseconds: item.audioMilliseconds, status: item.status,
                outcome: item.outcome, recovered: item.recovered, fineness: item.fineness,
                canPlay: item.audio == .available, retryEngines: item.retryEngines,
                aiEditUndone: differs ? item.aiEditUndone : nil, transcribing: item.transcription == .running)
        }

        // MARK: Items

        /// Thursday 3 December 2026, 4 PM in Los Angeles, in US English.
        private static let clock = DictationsClock(
            now: date(day: 3, hour: 16, minute: 0), locale: Locale(identifier: "en_US"), timeZone: timeZone)
        private static let timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt

        private static func date(day: Int, hour: Int, minute: Int) -> Date {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let components = DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)
            return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
        }

        private static func option(_ engine: SpeechEngineID) -> DictationEngineOption {
            DictationEngineOption(id: engine.rawValue, name: engine.displayName)
        }

        private static func fineness(raw: String, shown: String) -> DictationFineness? {
            Fineness.measure(raw: raw, output: shown).map {
                DictationFineness(
                    perMille: $0.perMille, line: $0.line, compactLine: $0.compactLine, popover: $0.popover)
            }
        }

        private static func item(
            _ id: String, day: Int, hour: Int, minute: Int, app: String, seconds: Double, decode: Int = 210,
            outcome: DictationItemOutcome? = .inserted, status: DictationItemStatus = .done, recovered: Bool = false,
            text: String, cleaned: String? = nil
        ) -> DictationDetailInput {
            let shown = cleaned ?? text
            return DictationDetailInput(
                id: id, createdAt: date(day: day, hour: hour, minute: minute), rawText: status == .done ? text : "",
                cleanedText: status == .done ? shown : "", status: status, outcome: outcome, recovered: recovered,
                appName: app, audioMilliseconds: Int(seconds * 1000), language: "English",
                engine: status == .done ? SpeechEngineID.ultra.displayName : nil,
                decodeMilliseconds: status == .done ? decode : nil,
                fineness: status == .done ? fineness(raw: text, shown: shown) : nil, cleanupRan: cleaned != nil,
                retryEngines: status == .done ? [option(.parakeetV2), option(.appleSpeech)] : [],
                isLastTranscript: id == notesID)
        }

        private static let notesID = "fixture-notes"

        private static let notes = item(
            notesID, day: 3, hour: 14, minute: 2, app: "Notes", seconds: 12,
            text: "Send the report today, then book the room for the planning review on Thursday and share the "
                + "agenda with everyone who joined last week.")

        private static let mail = item(
            "fixture-mail", day: 3, hour: 11, minute: 47, app: "Mail", seconds: 38, decode: 340,
            text: "Thanks for walking me through the new layout yesterday. I tried it on the train this morning and "
                + "the reading view is a real improvement, especially the wider margins and the quieter headers.\n"
                + "Two small things before we ship it. The search field still jumps when the sidebar collapses, and "
                + "the export sheet remembers the wrong folder after a restart. Neither should block the release, "
                + "but I would like both fixed in the first update.\nLet's look at the numbers together on Monday "
                + "and decide whether the beta can open to the wider group.")

        private static let browser = item(
            "fixture-safari", day: 3, hour: 9, minute: 15, app: "Safari", seconds: 6, outcome: .copied,
            text: "quiet coastal walks with a lighthouse and a cafe at the end")

        private static let messages = item(
            "fixture-messages", day: 2, hour: 17, minute: 30, app: "Messages", seconds: 4,
            text: "Running ten minutes late, start without me.")

        /// A model-route cleanup, handed to history through `historyFields` as the controller does
        /// (add-dictation-cleanup D11, task 11.2).
        private static let cleanedTranscript = CleanedTranscript(
            transcript: "um I think we should move the launch to Monday. The release notes are gonna need another "
                + "pass, and the screenshots show the old icon.",
            text: "I think we should move the launch to Monday. The release notes are going to need another pass, "
                + "and the screenshots show the old icon.",
            route: .model, reason: .none, trip: nil, modelID: ModelRegistry.s1MiniQ4KM.id, milliseconds: 180)

        private static let cleaned = item(
            "fixture-cleaned", day: 2, hour: 10, minute: 5, app: "TextEdit", seconds: 9,
            text: cleanedTranscript.transcript, cleaned: cleanedTranscript.historyFields.cleanedText)

        private static let recoveredItem = item(
            "fixture-recovered", day: 1, hour: 16, minute: 20, app: "Notes", seconds: 22, outcome: .recovered,
            recovered: true,
            text: "Ideas for the garden: move the raised beds closer to the fence, plant the tomatoes along the "
                + "south wall, and leave the corner by the shed for herbs.")

        private static let untranscribed = item(
            "fixture-untranscribed", day: 1, hour: 9, minute: 40, app: "Pages", seconds: 47, outcome: nil,
            status: .untranscribed, text: "")

        private static let items = [notes, mail, browser, messages, cleaned, recoveredItem, untranscribed]

        // MARK: Personalized items (add-personalization D19)

        /// Three kinds of replacement: a dictionary spelling, a name read on screen and a snippet.
        private static var personalized: DictationDetailInput {
            var input = item(
                "fixture-personal", day: 3, hour: 15, minute: 12, app: "Mail", seconds: 14,
                text: "um so Shivon Gallagher wants the pgvector numbers before Friday. Okonquo agreed. "
                    + "calendar link",
                cleaned: "Siobhan Gallagher wants the pgvector numbers before Friday. Okonkwo agreed. "
                    + "https://calendly.com/halo-demo/30-minutes")
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "Shivon Gallagher", replacement: "Siobhan Gallagher", kind: .alias,
                    source: .dictionary),
                DictationReplacementInput(
                    ordinal: 1, original: "Okonquo", replacement: "Okonkwo", kind: .fuzzy, source: .screen,
                    canAddToDictionary: true),
                DictationReplacementInput(
                    ordinal: 2, original: "calendar link", replacement: "https://calendly.com/halo-demo/30-minutes",
                    kind: .snippet, source: .snippet),
            ]
            return input
        }

        /// A snippet whose `{clipboard}` found no text: its popover carries the clipboard line.
        private static var clipboardItem: DictationDetailInput {
            var input = item(
                "fixture-clipboard", day: 3, hour: 15, minute: 40, app: "Slack", seconds: 5,
                text: "thanks Marid share link", cleaned: "Thanks Mairéad. Here is the link:")
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "Marid", replacement: "Mairéad", kind: .alias, source: .learned),
                DictationReplacementInput(
                    ordinal: 1, original: "share link", replacement: "Here is the link:", kind: .snippet,
                    source: .snippet, clipboardMissing: true),
            ]
            return input
        }

        /// Corrected with Correct…: the corrected text and the spelling Halo learned from it, with Undo.
        private static var learnedItem: DictationDetailInput {
            var input = item(
                "fixture-learned", day: 3, hour: 15, minute: 25, app: "Notes", seconds: 7,
                text: "Shivon Gallagher and Nev will review the pgvector numbers on Friday.",
                cleaned: "Siobhan Gallagher and Nev will review the pgvector numbers on Friday.")
            input.correctedText = "Siobhan Gallagher and Niamh will review the pgvector numbers on Friday."
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "Shivon Gallagher", replacement: "Siobhan Gallagher", kind: .alias,
                    source: .dictionary)
            ]
            input.learned = [DictationLearnedPair(wrong: "Nev", right: "Niamh")]
            return input
        }

        /// Corrected text shown; Undo AI Edit stays in place, turned off.
        private static var correctedItem: DictationDetailInput {
            var input = personalized
            input.correctedText =
                "Siobhan Gallagher wants the pgvector numbers before Friday; Okonkwo agreed. "
                + "https://calendly.com/halo-demo/30-minutes"
            return input
        }
    }

#endif
