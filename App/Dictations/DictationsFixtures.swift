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
            case noMatches, fieldGroup
            /// Personalization (add-personalization D19).
            case replacements, changes, replacementPopover, clipboardMissing, correct, learned, corrected
            /// The transcript player (add-transcript-player D17).
            case playerIdle, playerLoading, playerPaused, playerShort, playerLong, playerTriple, playerSpeed
            case playerChapters, playerSticky, playerUntimed, playerContrast, playerHover, playerJump
            /// Halo's short titles in the list and over the detail (add-notes-ai D17).
            case titles, titledDetail
        }

        /// The window around `sample`; List draws the library's table of the same dictations. `deleting` opens the
        /// main window's Delete Immediately sheet for the selected row or shown detail.
        static func window(
            _ sample: Sample, mode: LibraryViewMode = .timeline, deleting: Bool = false
        ) -> NSWindow {
            var state = windowState(sample)
            state.modes[.dictations] = mode
            let shown = Self.state(sample)
            if deleting, let id = shown.selection {
                state.alert = .deleteImmediately(rowIDs: [LibraryWindowState.rowID(.dictation, id)])
            }
            var actions = DictationsActions()
            let source = PlayerFixtureSource.source(for: sample)
            actions.playbackSource = { source }
            // Each window is captured before the next is made, so the override holds for this sample only.
            PlayerMotion.contrastOverride = sample == .playerContrast ? true : nil
            let window = LibraryFixtures.window(
                state, ownerView: LibraryOwnerViews.fixed(shown, actions: actions))
            switch sample {
            case .playerSpeed, .playerContrast: openDetail(window) { $0.playerView.speedChip.openPopover() }
            case .playerHover:
                openDetail(window) { detail in
                    // Over the second chapter, so the read-out shows its title and range.
                    let waveform = detail.playerView.waveform
                    waveform.showHover(at: CGPoint(x: waveform.bounds.width * 0.48, y: waveform.bounds.midY))
                }
            case .playerJump:
                openDetail(window) { detail in
                    // A user scroll while playing turns following off and shows Jump to Playing (D12).
                    guard
                        let scroll = CGEvent(
                            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -400, wheel2: 0,
                            wheel3: 0),
                        let event = NSEvent(cgEvent: scroll)
                    else { return }
                    detail.scrollWheel(with: event)
                }
            case .playerSticky:
                openDetail(window) { detail in
                    // As a user scroll does: the clip view keeps its x (the inset under the sidebar) and stops at the
                    // end of the document.
                    let bounds = detail.contentView.bounds
                    let end = (detail.documentView?.frame.height ?? 0) - bounds.height
                    detail.contentView.scroll(to: NSPoint(x: bounds.minX, y: min(bounds.minY + 420, end)))
                    detail.reflectScrolledClipView(detail.contentView)
                }
            case .changes: openDetail(window) { $0.changesExpanded = true }
            case .replacementPopover: openDetail(window) { $0.showReplacement(ordinal: 1) }
            case .clipboardMissing: openDetail(window) { $0.showReplacement(ordinal: 1) }
            case .correct: openDetail(window) { $0.correcting = true }
            default: break
            }
            return window
        }

        /// Dictations right after a Move to Trash: the Undo notice at the bottom of the detail column, and Trash in
        /// the sidebar (add-trash-everywhere D7).
        static func movedToTrashWindow() -> NSWindow {
            var state = windowState(.list)
            state.trash = Array(LibraryFixtures.trashedDictations.prefix(1))
            state.trashNotice = LibraryUndoNotice(text: "Moved to Trash", serial: 1)
            return LibraryFixtures.window(state, ownerView: LibraryOwnerViews.fixed(Self.state(.list)))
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
                .learned, .corrected, .playerIdle, .playerLoading, .playerPaused, .playerShort, .playerLong,
                .playerTriple, .playerSpeed, .playerChapters, .playerSticky, .playerUntimed, .playerContrast,
                .playerHover, .playerJump, .titledDetail:
                if let id = state.detail?.id { window.path = [.item(.dictation, id)] }
            case .empty, .historyOff, .historyOffRecovered, .unavailable, .list, .fieldGroup, .searchResults,
                .noMatches, .titles:
                break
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
            case .fieldGroup: [notesFollowUp] + items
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
            case .fieldGroup:
                build(
                    rows: listed(.fieldGroup).map { item in
                        var input = row(item)
                        if item.id == notes.id || item.id == notesFollowUp.id {
                            input.fieldGroupID = UUID(uuidString: "00000000-0000-4000-8000-000000000046")
                        }
                        return input
                    }, selection: mail.id)
            case .detail: build(selection: mail.id)
            case .titles: build(rows: items.map(titledRow), selection: mail.id)
            case .titledDetail: build(selection: mail.id) { $0.writtenTitle = writtenTitles[mail.id] }
            case .detailCleaned: build(selection: cleaned.id)
            case .playing:
                build(selection: mail.id) { input in
                    input.engine = SpeechEngineID.parakeetV2.displayName
                    input.previousEngine = SpeechEngineID.ultra.displayName
                    input.retryEngines = [option(.ultra), option(.appleSpeech)]
                    input.isPlaying = true
                    input.playbackPosition = 14.2
                    input.player = player(mail, isPlaying: true, engaged: true)
                }
            case .playerIdle: build(selection: mail.id) { $0.player = player(mail) }
            case .playerLoading:
                build(selection: mail.id) { input in
                    input.player = TranscriptPlayerState(id: mail.id, availability: .loading, duration: 38)
                }
            case .playerPaused, .playerSpeed:
                build(selection: mail.id) { $0.player = player(mail, engaged: true, notch: 3) }
            case .playerShort: build(selection: messages.id) { $0.player = player(messages, engaged: true) }
            case .playerLong, .playerSticky, .playerJump:
                personal(
                    {
                        var input = longItem
                        input.player = player(longItem, isPlaying: sample == .playerJump, engaged: true)
                        return input
                    }())
            case .playerTriple:
                build(selection: mail.id) { $0.player = player(mail, isPlaying: true, engaged: true, notch: 7) }
            case .playerChapters, .playerHover:
                build(selection: mail.id) { input in
                    var state = player(mail, engaged: true)
                    state.segments = [
                        PlayerSegment(start: 0, end: 11, title: "The new layout"),
                        PlayerSegment(start: 11, end: 27, title: "Two small fixes before shipping"),
                        PlayerSegment(start: 27, end: 38, title: "Numbers on Monday"),
                    ]
                    state.marks = [PlayerMark(time: 24, kind: .actionItem), PlayerMark(time: 34, kind: .decision)]
                    input.player = state
                }
            case .playerUntimed:
                build(selection: mail.id) { input in
                    var state = player(mail)
                    state.timed = false
                    input.player = state
                }
            case .playerContrast:
                build(selection: mail.id) { $0.player = player(mail, engaged: true, notch: 5) }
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
            var row = DictationRowInput(
                id: item.id, createdAt: item.createdAt, preview: item.status == .done ? item.shownText : "",
                appName: item.appName, audioMilliseconds: item.audioMilliseconds, status: item.status,
                outcome: item.outcome, recovered: item.recovered, fineness: item.fineness,
                canPlay: item.audio == .available, retryEngines: item.retryEngines,
                aiEditUndone: differs ? item.aiEditUndone : nil, transcribing: item.transcription == .running)
            row.writtenTitle = item.writtenTitle
            return row
        }

        private static let writtenTitles = [
            notesID: "Report, planning review room and agenda",
            "fixture-mail": "Feedback on the new layout",
            "fixture-messages": "Running ten minutes late",
        ]

        private static func titledRow(_ item: DictationDetailInput) -> DictationRowInput {
            var row = row(item)
            row.writtenTitle = writtenTitles[item.id]
            return row
        }

        /// A ready player for `item`, timed, at the fixture source's position.
        private static func player(
            _ item: DictationDetailInput, isPlaying: Bool = false, engaged: Bool = false, notch: Int = 2,
            duration: Double? = nil
        ) -> TranscriptPlayerState {
            TranscriptPlayerState(
                id: item.id, duration: duration ?? Double(item.audioMilliseconds ?? 0) / 1000, isPlaying: isPlaying,
                isEngaged: engaged, speedNotch: notch, timed: true)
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

        private static let notesFollowUp = item(
            "fixture-notes-follow-up", day: 3, hour: 14, minute: 3, app: "Notes", seconds: 5,
            text: "Add ten minutes to the agenda for questions.")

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

        /// A 45 minute dictation long enough to scroll, for the long, sticky and Jump to Playing player states.
        private static let longItem = item(
            "fixture-long", day: 3, hour: 9, minute: 15, app: "Notes", seconds: 2_700,
            text: [
                "Notes for the planning review. The first thing is the onboarding flow, which still asks for the "
                    + "microphone before it explains why, and three people in the study stopped right there.",
                "The second thing is the download step. It shows the size and the time left, which helped, but "
                    + "nobody understood what the hallmark meant until someone pointed at it.",
                "For the meetings work, the plan is to land capture first and the replay after it, with the same "
                    + "player as dictations so the speeds and the keyboard behave the same way in both places.",
                "On the numbers, the latency is fine on the newer machines and borderline on the base model, so "
                    + "we should measure again on the base model before we promise anything in the release notes.",
                "Questions for Thursday: who owns the release notes, whether the beta opens to the wider group, "
                    + "and what we do about the two bugs from last week if the fixes are not ready in time.",
                "Action items so far. Send the report today. Book the room for Thursday. Share the agenda with "
                    + "everyone who joined last week, and ask the design group for the new screens by Wednesday.",
                "One more thing on the player itself. The speed control should stay where it is, and the words "
                    + "should keep turning darker as they play, because that is what made the test sessions easy "
                    + "to follow.",
                "Before Thursday I also want the numbers from the last two weeks in one place, the crash reports "
                    + "grouped by build, and a short list of what changed in each build so the review stays short.",
                "For the design group: the empty states read well, the toasts are still too wordy, and the settings "
                    + "window should open on the pane that matches what the person was just doing.",
                "If the beta opens to the wider group, we need the support page ready, the known issues written up "
                    + "in plain words, and someone watching the feedback channel for the first two days.",
                "That is everything for now. I will add the decisions after the review and send the summary to "
                    + "the whole team the same afternoon.",
            ].joined(separator: "\n"))

        // MARK: Personalized items (add-personalization D19)

        /// Three kinds of replacement: a dictionary spelling, a name read on screen and a snippet.
        private static var personalized: DictationDetailInput {
            var input = item(
                "fixture-personal", day: 3, hour: 15, minute: 12, app: "Mail", seconds: 14,
                text: "um so John Miller wants the pgvector numbers before Friday. Okonquo agreed. "
                    + "calendar link",
                cleaned: "Jon Miller wants the pgvector numbers before Friday. Okonkwo agreed. "
                    + "https://calendly.com/halo-demo/30-minutes")
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "John Miller", replacement: "Jon Miller", kind: .alias,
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
                text: "thanks Camron share link", cleaned: "Thanks Cameron. Here is the link:")
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "Camron", replacement: "Cameron", kind: .alias, source: .learned),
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
                text: "John Miller and Kameron will review the pgvector numbers on Friday.",
                cleaned: "Jon Miller and Kameron will review the pgvector numbers on Friday.")
            input.correctedText = "Jon Miller and Cameron will review the pgvector numbers on Friday."
            input.replacements = [
                DictationReplacementInput(
                    ordinal: 0, original: "John Miller", replacement: "Jon Miller", kind: .alias,
                    source: .dictionary)
            ]
            input.learned = [DictationLearnedPair(wrong: "Kameron", right: "Cameron")]
            return input
        }

        /// Corrected text shown; Undo AI Edit stays in place, turned off.
        private static var correctedItem: DictationDetailInput {
            var input = personalized
            input.correctedText =
                "Jon Miller wants the pgvector numbers before Friday; Okonkwo agreed. "
                + "https://calendly.com/halo-demo/30-minutes"
            return input
        }
    }

    /// A playback source with a synthetic envelope and timeline for the player snapshots (no audio files).
    @MainActor final class PlayerFixtureSource: TranscriptPlaybackSource {
        let envelope: WaveformEnvelope
        let timeline: WordTimeline?
        let duration: Double
        var playbackPosition: Double

        init(text: String, duration: Double, position: Double, timed: Bool = true) {
            self.duration = duration
            playbackPosition = position
            envelope = Self.speechEnvelope(seconds: duration)
            let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
            let step = max(duration * 1000 / Double(max(tokens.count, 1)), 1)
            let words = tokens.enumerated().map { index, token in
                TranscriptWord(
                    text: token, startMilliseconds: Int(Double(index) * step),
                    endMilliseconds: Int(Double(index + 1) * step * 0.85))
            }
            timeline = timed ? WordTimeline(shownText: text, words: words, language: .en) : nil
        }

        /// Syllable bursts under a slow phrase contour with pauses, deterministic.
        static func speechEnvelope(seconds: Double) -> WaveformEnvelope {
            let count = Int(seconds * Double(WaveformEnvelope.peaksPerSecond))
            var peaks = [Float](repeating: 0, count: count)
            var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
            for index in 0..<count {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = Double(seed >> 40) / Double(1 << 24)
                let t = Double(index) / Double(WaveformEnvelope.peaksPerSecond)
                let phrase = max(0, sin(t * 0.9) * 0.5 + 0.55)
                let syllable = pow(abs(sin(t * 9.5)), 2)
                // Thinking pauses of a minute or more in a long dictation, so its reduced contour keeps gaps (D10).
                let thinking = seconds > 600 && sin(t * 0.011) > 0.8 ? 0.02 : 1
                let pause = (sin(t * 0.37) > 0.92 ? 0.05 : 1) * thinking
                peaks[index] = Float(min(1, (0.08 + phrase * syllable * 0.8 + noise * 0.08) * pause))
            }
            return WaveformEnvelope(peaks: peaks)
        }

        func waveformLevels(columns: Int) -> [Double] {
            envelope.columns(width: Double(columns), pointsPerColumn: 1).map { WaveformEnvelope.level($0) }
        }

        func rulerTicks(width: Double) -> [PlayerTick] {
            TimeRuler.ticks(duration: duration, width: width).map {
                PlayerTick(x: $0.x, isMajor: $0.isMajor, label: $0.label)
            }
        }

        func spokenWords(near seconds: Double) -> [String] {
            timeline?.words(near: Int(seconds * 1000)) ?? []
        }

        func readingHighlight(at seconds: Double) -> ReadingHighlight? {
            guard let timeline, timeline.isUsable else { return nil }
            let milliseconds = Int(seconds * 1000)
            let current = timeline.current(at: milliseconds)
            return ReadingHighlight(
                playedUpperBound: timeline.playedUpperBound(at: milliseconds),
                current: current.map { timeline.entries[$0].range }, currentMilliseconds: 300)
        }

        func wordStart(at location: Int) -> Double? { nil }
        func wordStart(from seconds: Double, forward: Bool) -> Double? { nil }

        private static var sources: [String: PlayerFixtureSource] = [:]

        /// The source for a sample, kept for the run (the view holds it weakly).
        static func source(for sample: DictationsFixtures.Sample) -> PlayerFixtureSource? {
            guard let detail = DictationsFixtures.state(sample).detail, let player = detail.player else { return nil }
            let key = "\(sample)"
            if let source = sources[key] { return source }
            let position: Double =
                switch sample {
                case .playerIdle, .playerLoading, .playerUntimed: 0
                case .playerShort: 1.6
                case .playerLong, .playerSticky, .playerJump: 1_210
                default: 14.2
                }
            let source = PlayerFixtureSource(text: detail.shownText, duration: player.duration, position: position)
            sources[key] = source
            return source
        }
    }

#endif
