#if DEBUG
    import AppKit
    import HaloData
    import HaloUI
    import SwiftUI

    /// Fixed library states for whole-window snapshots and hosted tests (add-library-views D15): a fixed instant,
    /// time zone and locale, 30 items across three kinds with distinct dictation text, two nested folders, a
    /// three-level tag tree, four trashed notes, two trashed meetings, a trashed word, a trashed spelling and a
    /// trashed snippet. Windows built from it show this data only,
    /// never the user's.
    enum LibraryFixtures {
        /// 2026-12-04T15:00:00Z: Friday 4 December, 7:00 in Los Angeles.
        static let now = Date(timeIntervalSince1970: 1_796_396_400)

        static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            calendar.locale = Locale(identifier: "en_US")
            return calendar
        }()

        /// Every section this change can show: what `add-notes-editor` turns on, with Meetings.
        static let registry = LibrarySectionRegistry(
            shipped: [.home, .notes, .meetings, .dictations, .folders, .tags, .trash])

        /// What users get in this build: Home, Calendar, Meetings and Dictations (Ask needs a library, which fixtures
        /// have not).
        static let shipping = LibrarySectionRegistry(
            shipped: LibrarySectionRegistry.shipping.shipped.subtracting([.ask]))

        static let folders = [
            LibraryFolder(id: "folder-work", parentID: nil, name: "Work", noteCount: 4),
            LibraryFolder(id: "folder-clients", parentID: "folder-work", name: "Clients", noteCount: 3),
        ]

        static let tags = [
            LibraryTag(id: "tag-launch", path: "project/halo/launch", noteCount: 3),
            LibraryTag(id: "tag-pricing", path: "project/halo/pricing", noteCount: 2),
            LibraryTag(id: "tag-review", path: "review", noteCount: 3),
        ]

        /// Cleaned dictation text by id; the first line is the row's preview.
        static let texts: [String: String] = Dictionary(
            uniqueKeysWithValues: dictationSeeds.map { ($0.id, $0.text) })

        static let snapshot = LibrarySnapshot(
            meetings: meetingSeeds.map { seed in
                let facts = meetingFacts[seed.id]
                return LibraryItem(
                    id: seed.id, title: seed.title, createdAt: seed.at, kind: .meeting, appName: facts?.app,
                    audioMilliseconds: facts?.ms, meetingPhase: facts?.phase, inPerson: facts?.app == nil)
            },
            notes: noteSeeds.map { seed in
                LibraryItem(
                    id: seed.id, title: seed.title, createdAt: seed.at, kind: .note, folderID: seed.folder,
                    tagIDs: seed.tags)
            },
            dictations: dictationSeeds.enumerated().map { index, seed in
                LibraryItem(
                    id: seed.id, title: "Dictation", createdAt: seed.at, kind: .dictation,
                    preview: preview(seed), hasCopyText: !seed.text.isEmpty,
                    appName: fixtureApps[index % fixtureApps.count],
                    audioMilliseconds: 2_000 + seed.text.count * 70, recovered: index == 4,
                    fineness: index % 3 == 1 ? cleanedUp : nil)
            },
            folders: folders, tags: tags)

        /// Each sample meeting's call app (nil in person), duration and phase.
        private static let meetingFacts: [String: (app: String?, ms: Int, phase: MeetingPhase)] = [
            "meeting-1": ("Zoom", 2_530_000, .done),
            "meeting-2": ("Microsoft Teams", 3_482_000, .failed(stoppedMilliseconds: 1_122_000)),
            "meeting-3": (nil, 1_540_000, .done),
            "meeting-4": ("Zoom", 3_723_000, .done),
        ]

        /// The apps the sample dictations were spoken into.
        private static let fixtureApps = ["Mail", "Notes", "Slack", "Messages", "Safari"]

        /// A dictation cleanup touched, worded as `HaloCore.Fineness` words 962 per mille.
        private static let cleanedUp = DictationFineness(
            perMille: 962, line: "96% your words, 4% cleaned up", compactLine: "96% your words",
            popover: "fineness 962")

        static let trash: [LibraryTrashItem] = [
            trashed("trash-1", "Old roadmap", day: -3, hour: 16, minute: 20),
            trashed("trash-2", "Scratch ideas", day: -1, hour: 9, minute: 5),
            trashed("trash-3", "Draft announcement", day: -10, hour: 11, minute: 40),
            trashed("trash-4", "Untitled", day: -25, hour: 14, minute: 0),
            trashed("trash-meeting-1", "Vendor call", day: -2, hour: 11, minute: 10, kind: .meeting),
            trashed("trash-meeting-2", "Meeting", day: -12, hour: 15, minute: 45, kind: .meeting),
            trashed("trash-word-1", "kubectl", day: -4, hour: 10, minute: 15, kind: .word),
            trashed("trash-spelling-1", "cube cuttle", day: -4, hour: 10, minute: 16, kind: .spelling),
            trashed("trash-snippet-1", "my address", day: -6, hour: 8, minute: 30, kind: .snippet),
        ]

        /// A ready window state on `destination` in `mode`, with the fixture library and the footer naming the
        /// installed model. Dictations is owned by history, as in the live window (`LibraryOwnerViews.sections`);
        /// its screens are the `dictations-*` entries, drawn through `LibraryOwnerViews.fixed`.
        @MainActor static func state(
            registry: LibrarySectionRegistry = registry, destination: LibraryDestination = .section(.home),
            mode: LibraryViewMode = .timeline
        ) -> LibraryWindowState {
            var state = LibraryWindowState(
                registry: registry, snapshot: snapshot,
                trash: registry.keepsTrash
                    ? trash.filter {
                        if let kind = $0.kind { return registry.visibleKinds.contains(kind) || kind.isTrashOnly }
                        return registry.shipped.contains(.people)
                    } : [],
                destination: destination, modes: [destination.section: mode],
                searchHints: SearchQuery.hints(visibleKinds: LibraryWindowModel.scopes(registry.visibleKinds)),
                footer: LibraryFooter(modelName: "Parakeet Ultra"), texts: texts, calendar: calendar,
                fixedNow: now, ownedSections: LibraryOwnerViews.sections)
            if !registry.showsNoteActions {
                state.snapshot.folders = []
                state.snapshot.tags = []
            }
            return state
        }

        // MARK: Snapshot states (D15)

        /// The main window showing `state`; `focusSearch` opens the toolbar search field once it appears. A query
        /// is typed once the window shows, in the appearance the snapshot gives it, as a person types it.
        /// `ownerView` supplies fixed owner views (`LibraryOwnerViews.fixed`).
        @MainActor static func window(
            _ state: LibraryWindowState, focusSearch: Bool = false,
            ownerView: @escaping @MainActor (LibraryItemRef) -> AnyView? = { _ in nil }
        ) -> NSWindow {
            guard focusSearch || state.isSearching else {
                return MainWindowController.makeWindow(state: state, ownerView: ownerView)
            }
            var first = state
            first.lens.query = ""
            first.search = nil
            var shown = state
            if focusSearch { shown.focusSearchRequest += 1 }
            return MainWindowController.makeWindow(state: first, then: shown, ownerView: ownerView)
        }

        /// What users get in this build, on `destination` in `mode`.
        @MainActor static func shipped(
            _ destination: LibraryDestination = .section(.home), mode: LibraryViewMode = .timeline
        ) -> LibraryWindowState {
            state(registry: shipping, destination: destination, mode: mode)
        }

        /// Never open this store. The locked form has no pending key and Sources has no folder capability.
        private static func vaultStore() -> LocalStore {
            LocalStore(
                root: FileManager.default.temporaryDirectory.appending(path: "halo-snapshot-\(UUID().uuidString)"),
                keys: MemoryKeyStore())
        }

        /// `graphSources` adds the Calendar History and Contacts rows, as the app shows them.
        @MainActor static func vaultSources(
            _ phase: VaultImportCoordinator.Phase, graphSources: Bool = false
        ) -> NSWindow {
            var state = state(registry: shipping, destination: .section(.sources))
            state.ownedSections.insert(.sources)
            let store = vaultStore()
            let coordinator = VaultImportCoordinator.snapshot(phase, store: store)
            var connected: VaultGraphSources?
            if graphSources {
                let sources = VaultGraphSources(
                    store: store,
                    calendar: CalendarService(store: CalendarStore(backend: CalendarFixtureBackend(events: []))),
                    contacts: .init(access: { .full }, request: {}, enumerate: { _ in }), gate: NotesWorkGate(),
                    verifyRecovery: { false }, civilCalendar: { LibraryFixtures.calendar },
                    notifications: NotificationCenter())
                sources.showSnapshot()
                connected = sources
            }
            return window(state) { [connected] ref in
                guard ref == .section(.sources) else { return nil }
                return AnyView(
                    VaultSourcesView(
                        coordinator: coordinator, pick: {}, appleNotesHelp: {}, verifyRecovery: { false },
                        forget: { _ in }, graphSources: connected))
            }
        }

        /// The locked Enter Recovery Key sheet over a store that was never opened, so the form is empty. The live
        /// sheet is not shareable, so the capture asks for a window the window server will not draw; the fixture
        /// opts its own sheet in for the Debug run and puts the flag back when the entry is done.
        @MainActor static func openLockedVault(in parent: NSWindow) async throws -> @MainActor () -> Void {
            let recovery = VaultRecovery(store: vaultStore())
            VaultRecovery.allowsSnapshotCapture = true
            let presentation = Task { await recovery.verify(in: parent, locked: true) }
            do {
                var sheet: NSWindow?
                for _ in 0..<100 where sheet == nil {
                    try await Task.sleep(for: .milliseconds(20))
                    sheet = parent.attachedSheet
                }
                guard let sheet, recovery.status == .locked, sheet.sharingType == .readOnly else {
                    throw WindowSnapshot.SnapshotError.missingWindow
                }
                return {
                    presentation.cancel()
                    if sheet.sheetParent === parent { parent.endSheet(sheet, returnCode: .cancel) }
                    VaultRecovery.allowsSnapshotCapture = false
                }
            } catch {
                presentation.cancel()
                VaultRecovery.allowsSnapshotCapture = false
                throw error
            }
        }

        /// The shipping build with a library that loaded with no items.
        @MainActor static func emptyLibrary(_ section: LibrarySection) -> LibraryWindowState {
            var state = shipped(.section(section))
            state.snapshot = .empty
            state.recordMeetingHint = "⌥⌘R"
            return state
        }

        /// Meetings while a call records: the now line and the recording row's gold dot, a meeting writing its final
        /// transcript, and the earlier meetings with their source, duration and state.
        @MainActor static var meetingsRecording: LibraryWindowState {
            var state = shipped(.section(.meetings))
            state.recordMeetingHint = "⌥⌘R"
            state.snapshot.meetings.insert(
                contentsOf: [
                    LibraryItem(
                        id: "meeting-live", title: "Weekly sync", createdAt: local(day: 0, hour: 6, minute: 48),
                        kind: .meeting, appName: "Zoom", meetingPhase: .recording),
                    LibraryItem(
                        id: "meeting-writing", title: "Meeting", createdAt: local(day: 0, hour: 6, minute: 2),
                        kind: .meeting, appName: "Slack", audioMilliseconds: 1_204_000, meetingPhase: .writing),
                ], at: 0)
            return state
        }

        /// `state` with Control and Option chosen while VoiceOver runs: Home names no key and says why (issue #134).
        @MainActor static func voiceOver(_ state: LibraryWindowState) -> LibraryWindowState {
            var state = state
            state.dictationKeyName = nil
            return state
        }

        @MainActor static func load(_ load: LibraryLoadState) -> LibraryWindowState {
            var state = shipped()
            state.snapshot = .empty
            state.load = load
            return state
        }

        /// The library could not open on a nearly full disk (QA RES-3).
        @MainActor static var outOfSpace: LibraryWindowState {
            var state = load(.unavailable)
            state.outOfSpace = true
            return state
        }

        @MainActor static var noModel: LibraryWindowState {
            var state = shipped()
            state.footer = LibraryFooter()
            return state
        }

        /// Today in the fixture's time zone.
        static var today: DateInterval { calendar.dateInterval(of: .day, for: now)! }

        /// The Lens on a day with no dictations: the filtered-empty state.
        @MainActor static var lensEmpty: LibraryWindowState {
            var state = shipped()
            state.lens.range = calendar.dateInterval(of: .day, for: local(day: -5, hour: 12, minute: 0))
            return state
        }

        /// Notes and dictations this week tagged `project/halo` (with its descendants).
        @MainActor static var lensed: LibraryWindowState {
            var state = Self.state()
            state.lens.range = calendar.dateInterval(of: .weekOfYear, for: now)
            state.lens.tagPaths = ["project/halo"]
            return state
        }

        @MainActor static var multiselect: LibraryWindowState {
            var state = Self.state(mode: .list)
            state.selection = ["dictation:dictation-1", "note:note-1", "dictation:dictation-2"]
            return state
        }

        /// Dictations in Trash (add-trash-everywhere): one with words, one trashed before it was transcribed whose own
        /// Keep dictations window ends in 3 days, sooner than the purge.
        static let trashedDictations: [LibraryTrashItem] = {
            let worded = local(day: -2, hour: 10, minute: 15)
            let untitled = local(day: -6, hour: 17, minute: 45)
            return [
                LibraryTrashItem(
                    id: "dictation-trash-1", title: "Call the bank about the card before Monday", trashedAt: worded,
                    eraseAt: worded.addingTimeInterval(30 * 86_400), kind: .dictation),
                LibraryTrashItem(
                    id: "dictation-trash-2", title: "", trashedAt: untitled,
                    eraseAt: now.addingTimeInterval(3 * 86_400), kind: .dictation),
            ]
        }()

        /// Trash with notes and dictations, one dictation selected.
        @MainActor static var trashMixed: LibraryWindowState {
            var state = Self.state(destination: .section(.trash))
            state.trash = trash + trashedDictations
            state.selection = ["dictation:dictation-trash-1"]
            return state
        }

        /// The shipping build's Trash: dictations only, its sidebar row shown because it holds them.
        @MainActor static var trashDictations: LibraryWindowState {
            var state = shipped(.section(.trash))
            state.trash = trashedDictations
            return state
        }

        @MainActor static var emptyTrash: LibraryWindowState {
            var state = Self.state(destination: .section(.trash))
            state.trash = []
            return state
        }

        @MainActor static func overlay(
            _ mode: CommandOverlayState.Mode, registry: LibrarySectionRegistry = registry
        ) -> LibraryWindowState {
            var state = Self.state(registry: registry)
            state.overlay = mode
            return state
        }

        /// The shipping build searching dictation text for `text` on `destination`. Hits are the dictations whose
        /// text holds the query's first word, with that word marked as the store's `snippet()` marks it; problems
        /// come from the real parser.
        @MainActor static func searching(
            _ text: String, range: DateInterval? = nil, mode: LibraryViewMode = .timeline,
            destination: LibraryDestination = .section(.home)
        ) -> LibraryWindowState {
            let state = shipped(destination, mode: mode)
            let word = String(text.split(separator: " ").first ?? "")
            let hits = dictationSeeds.filter { wordRange(word, in: $0.text) != nil }
                .filter { seed in range.map { $0.start <= seed.at && seed.at < $0.end } ?? true }
                .map { seed in
                    SearchHitValue(
                        id: seed.id, kind: .dictation, title: preview(seed), createdAt: seed.at,
                        excerpt: marked(seed.text, word))
                }
            return searchState(state, text: text, range: range, hits: hits, total: hits.count)
        }

        /// Word results, or none, with the items that mean something close under them (add-context-retrieval D11).
        @MainActor static func searchSimilar(_ text: String) -> LibraryWindowState {
            var state = searching(text, mode: .list)
            state.search?.addSimilar(
                [
                    SearchHitValue(
                        id: "similar-note", kind: .note, title: "Lisbon plans",
                        createdAt: now.addingTimeInterval(-900_000),
                        excerpt:
                            "Renew the travel documents before the flights are booked, the office takes three weeks."),
                    SearchHitValue(
                        id: "similar-meeting", kind: .meeting, title: "Trip check-in",
                        createdAt: now.addingTimeInterval(-400_000),
                        excerpt: "Jon still needs an appointment at the consulate."),
                    SearchHitValue(
                        id: "similar-dictation", kind: .dictation, title: "Ask Jon to ring the embassy on Monday.",
                        createdAt: now.addingTimeInterval(-200_000), excerpt: nil),
                ], calendar: calendar)
            return state
        }

        /// The store's 200-hit cap in grouped results: "Showing 200 of 1,204".
        @MainActor static var searchCapped: LibraryWindowState {
            let hits = (0..<200).map { index in
                let seed = dictationSeeds[index % dictationSeeds.count]
                return SearchHitValue(
                    id: "\(seed.id)-\(index)", kind: .dictation, title: preview(seed),
                    createdAt: seed.at.addingTimeInterval(-Double(index / dictationSeeds.count) * 7 * 86_400),
                    excerpt: marked(seed.text, "the"))
            }
            return searchState(shipped(mode: .list), text: "the", range: nil, hits: hits, total: 1_204)
        }

        /// Forty-word excerpts at the narrowest window: the match in the middle, as `snippet()` centers it, and in a
        /// meeting's or note's second line.
        @MainActor static var searchNarrow: NSWindow {
            let words = """
                Before we close the quarter I want the numbers in one place, so start with the renewals, then the two \
                new accounts, then pricing for the larger teams, and finish with what Jon needs from finance before \
                the board sees any of it on Thursday afternoon.
                """
            let hits: [(ItemKind, String)] = [(.note, "Quarter close"), (.dictation, preview(dictationSeeds[0]))]
            let groups = hits.map { kind, title in
                SearchGroupValue(
                    kind: kind,
                    hits: [
                        SearchHitValue(
                            id: "narrow", kind: kind, title: title, createdAt: dictationSeeds[0].at,
                            excerpt: marked(words, "pricing"))
                    ], total: 1)
            }
            var state = shipped(mode: .list)
            state.lens.query = "pricing"
            state.search = SearchResultsState(
                query: "pricing", groups: groups, problems: [], section: state.section, registry: state.registry,
                kinds: state.currentKinds, range: nil, calendar: calendar, now: now)
            let window = window(state)
            window.setContentSize(
                NSSize(width: HaloTokens.Layout.mainWindowWidthMin, height: HaloTokens.Layout.mainWindowHeightMin))
            return window
        }

        @MainActor private static func searchState(
            _ state: LibraryWindowState, text: String, range: DateInterval?, hits: [SearchHitValue], total: Int
        ) -> LibraryWindowState {
            var state = state
            state.lens.query = text
            state.lens.range = range
            let problems = SearchQuery.parse(
                text, visibleKinds: LibraryWindowModel.scopes(state.registry.visibleKinds)
            ).problems
            state.search = SearchResultsState(
                query: text, groups: hits.isEmpty ? [] : [SearchGroupValue(kind: .dictation, hits: hits, total: total)],
                problems: problems, section: state.section, registry: state.registry, kinds: state.currentKinds,
                range: range, calendar: calendar, now: now)
            return state
        }

        /// What the store's `snippet()` returns: about 40 words around the first whole-word, case-insensitive
        /// `word`, the match between the excerpt markers and an ellipsis where the text goes on.
        private static func marked(_ text: String, _ word: String) -> String {
            guard let found = wordRange(word, in: text) else { return text }
            let marked =
                String(text[..<found.lowerBound]) + String(Excerpt.matchStart) + String(text[found])
                + String(Excerpt.matchEnd) + String(text[found.upperBound...])
            let words = marked.split(whereSeparator: \.isWhitespace)
            let hit = words.firstIndex { $0.contains(Excerpt.matchStart) } ?? 0
            let start = max(0, min(hit - 20, words.count - 40))
            let end = min(words.count, start + 40)
            return (start > 0 ? "…" : "") + words[start..<end].joined(separator: " ") + (end < words.count ? "…" : "")
        }

        /// The first whole-word, case-insensitive occurrence of `word`, as FTS5 matches a token.
        private static func wordRange(_ word: String, in text: String) -> Range<String.Index>? {
            text.range(
                of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b",
                options: [.regularExpression, .caseInsensitive])
        }

        /// A dictation's row title: the first line of its text, as the store's preview reads it.
        private static func preview(_ seed: Seed) -> String {
            seed.text.split(separator: "\n").first.map(String.init) ?? "Dictation"
        }

        // MARK: The Timeline rail (improve-timeline D14)

        /// 14:18 on Friday 4 December 2026 in Los Angeles, the mockup's "now" (`light-07-window.png`).
        static let railNowDate = local(day: 0, hour: 14, minute: 18)

        /// Home in the shipping build at 14:18: dictations over five days ending today, 13 of them on Wednesday,
        /// three hours between two of today's, and four last week. Already seen, so nothing draws in.
        @MainActor static var railNow: LibraryWindowState {
            railState(shipped(), dictations: railSeeds)
        }

        /// `railNow` with Home's offer to teach Halo the person's words (add-word-calibration D15).
        @MainActor static var railTeachOffer: LibraryWindowState {
            var state = railNow
            state.offersWordCalibration = true
            return state
        }

        /// `railNow` with Wednesday's 11:04 row at the top, so Wednesday's header has scrolled away and is pinned.
        @MainActor static var railPast: LibraryWindowState {
            var state = railNow
            state.timelineTopID = "dictation:rail-wed-6"
            return state
        }

        /// Two dictations today, 3.5 hours apart.
        @MainActor static var railGap: LibraryWindowState {
            railState(
                shipped(),
                dictations: [
                    railDictation("gap-1", "Push the release review to after lunch.", day: 0, hour: 9, minute: 0),
                    railDictation(
                        "gap-2",
                        "Lunch ran long, so the release review starts at one instead; move the pricing walkthrough to "
                            + "Thursday morning and ask Cameron to send the updated deck to the whole team before then.",
                        day: 0, hour: 12, minute: 30),
                ])
        }

        /// One dictation today.
        @MainActor static var railSingle: LibraryWindowState {
            railState(
                shipped(),
                dictations: [
                    railDictation(
                        "single", "Thanks for the notes, I'll fold them into the draft tonight.", day: 0, hour: 13,
                        minute: 42)
                ])
        }

        /// Dictations yesterday and earlier only: today's header and the now line with nothing above them today.
        @MainActor static var railTodayEmpty: LibraryWindowState {
            let today = calendar.startOfDay(for: railNowDate)
            return railState(shipped(), dictations: railSeeds.filter { $0.createdAt < today })
        }

        /// `railNow` while Halo listens: the now line is gold-ink.
        @MainActor static var railListening: LibraryWindowState {
            var state = railNow
            state.isLive = true
            return state
        }

        /// The fixture registry plus Meetings (what `add-meeting-capture` turns on), with notes and meetings among
        /// the dictations: dot, square and ring.
        @MainActor static var railKinds: LibraryWindowState {
            railState(
                state(
                    registry: LibrarySectionRegistry(
                        shipped: [.home, .notes, .meetings, .dictations, .folders, .tags, .trash])),
                dictations: railSeeds,
                notes: [
                    LibraryItem(
                        id: "rail-note-1", title: "Release checklist", createdAt: local(day: 0, hour: 10, minute: 30),
                        kind: .note, folderID: "folder-work"),
                    LibraryItem(
                        id: "rail-note-2", title: "Pricing tiers draft", createdAt: local(day: -1, hour: 13, minute: 0),
                        kind: .note, tagIDs: ["tag-pricing"]),
                ],
                meetings: [
                    LibraryItem(
                        id: "rail-meeting-1", title: "Design review", createdAt: local(day: 0, hour: 13, minute: 0),
                        kind: .meeting),
                    LibraryItem(
                        id: "rail-meeting-2", title: "Northwind kickoff",
                        createdAt: local(day: -1, hour: 9, minute: 15),
                        kind: .meeting),
                ])
        }

        /// `railNow` with today's 09:12 row selected and the list focused.
        @MainActor static var railSelected: LibraryWindowState {
            var state = railNow
            state.selection = ["dictation:rail-today-2"]
            return state
        }

        /// `railNow` with a custom Lens range that ended last week: its newest rows at the bottom, no now line.
        @MainActor static var railPastRange: LibraryWindowState {
            var state = railNow
            state.lens.range = DateInterval(
                start: calendar.startOfDay(for: local(day: -11, hour: 12, minute: 0)),
                end: calendar.startOfDay(for: local(day: -6, hour: 12, minute: 0)))
            return state
        }

        /// `base` at 14:18 with these items, already seen through the newest one.
        @MainActor private static func railState(
            _ base: LibraryWindowState, dictations: [HaloUI.LibraryItem], notes: [HaloUI.LibraryItem] = [],
            meetings: [HaloUI.LibraryItem] = []
        ) -> LibraryWindowState {
            var state = base
            state.snapshot = LibrarySnapshot(
                meetings: meetings, notes: notes, dictations: dictations, folders: base.snapshot.folders,
                tags: base.snapshot.tags)
            state.fixedNow = railNowDate
            state.railSeenThrough = (meetings + notes + dictations).map(\.createdAt).max()
            return state
        }

        private static func railDictation(_ id: String, _ text: String, day: Int, hour: Int, minute: Int)
            -> HaloUI.LibraryItem
        {
            LibraryItem(
                id: "rail-\(id)", title: "Dictation", createdAt: local(day: day, hour: hour, minute: minute),
                kind: .dictation, preview: text, appName: fixtureApps[text.count % fixtureApps.count],
                audioMilliseconds: 2_000 + text.count * 70, fineness: text.count % 3 == 1 ? cleanedUp : nil)
        }

        private static let railSeeds: [HaloUI.LibraryItem] = [
            railDictation(
                "week-1", "Confirm the offsite headcount with the venue by Wednesday.", day: -10, hour: 10, minute: 0),
            railDictation(
                "week-2", "Draft the agenda for the planning day and share it with Jon.", day: -10, hour: 15,
                minute: 30),
            railDictation(
                "week-3", "Order the replacement charger for the conference room display.", day: -8, hour: 9, minute: 45
            ),
            railDictation(
                "week-4", "Remind everyone the office is closed on Thursday and Friday.", day: -7, hour: 16, minute: 10),
            railDictation(
                "mon-1", "Start the week by clearing the review queue before standup.", day: -4, hour: 10, minute: 15),
            railDictation(
                "mon-2", "Ask finance when the new expense policy takes effect.", day: -4, hour: 11, minute: 30),
            railDictation(
                "tue-1", "The staging build fails only when the cache is cold.", day: -3, hour: 9, minute: 20),
            railDictation(
                "tue-2", "Tell Jon the contract redlines are ready for their pass.", day: -3, hour: 13, minute: 10),
            railDictation("tue-3", "Pick up the prescription on the way home tonight.", day: -3, hour: 16, minute: 45),
            railDictation(
                "wed-1", "Morning plan: interviews at ten, then the pricing review.", day: -2, hour: 8, minute: 10),
            railDictation(
                "wed-2", "Send Cameron the updated screenshots for the press kit.", day: -2, hour: 8, minute: 42),
            railDictation(
                "wed-3", "The second candidate had the clearest answer on tradeoffs.", day: -2, hour: 9, minute: 15),
            railDictation(
                "wed-4", "Book a room for Friday's design critique, ideally the corner one.", day: -2, hour: 9,
                minute: 58),
            railDictation(
                "wed-5", "Pricing review: keep three tiers and drop the annual-only plan.", day: -2, hour: 10,
                minute: 30),
            railDictation(
                "wed-6", "Ask Jon whether the team plan needs a seat minimum.", day: -2, hour: 11, minute: 4),
            railDictation(
                "wed-7", "Lunch order for the team: two vegetarian, one without nuts.", day: -2, hour: 11, minute: 50),
            railDictation(
                "wed-8", "Reply to the recruiter that Tuesday afternoon works for the panel.", day: -2, hour: 12,
                minute: 35),
            railDictation(
                "wed-9", "The onboarding copy should say what happens to audio, plainly.", day: -2, hour: 13, minute: 20
            ),
            railDictation(
                "wed-10", "File the bug about the export dialog losing the chosen folder.", day: -2, hour: 14, minute: 5
            ),
            railDictation(
                "wed-11", "Thank the support team for turning the backlog around this week.", day: -2, hour: 14,
                minute: 50),
            railDictation("wed-12", "Move the one-on-one with Jon to Thursday morning.", day: -2, hour: 15, minute: 40),
            railDictation(
                "wed-13", "Wrap-up: interviews done, pricing settled, two bugs filed.", day: -2, hour: 16, minute: 25),
            railDictation(
                "thu-1", "Check the travel booking for next month's customer visit.", day: -1, hour: 8, minute: 30),
            railDictation(
                "thu-2", "Jon wants to own the migration; pair him with Cameron for the first week.", day: -1, hour: 10,
                minute: 2),
            railDictation(
                "thu-3", "Forward the signed order form to legal and finance.", day: -1, hour: 11, minute: 45),
            railDictation(
                "thu-4", "The demo build is ready; record the walkthrough tomorrow.", day: -1, hour: 15, minute: 20),
            railDictation(
                "thu-5", "Water the plants and take the recycling out tonight.", day: -1, hour: 17, minute: 5),
            railDictation(
                "today-1", "Record the demo walkthrough before the office fills up.", day: 0, hour: 8, minute: 5),
            railDictation(
                "today-2", "Send the pricing deck to Cameron before the call and copy Jon.", day: 0, hour: 9, minute: 12
            ),
            railDictation(
                "today-3", "Move the weekly sync to 10:30 so it misses the school run.", day: 0, hour: 9, minute: 40),
            railDictation(
                "today-4", "Notes from the design review: tighten the empty states first.", day: 0, hour: 12, minute: 55
            ),
            railDictation(
                "today-5", "Draft reply to Jon: yes to Thursday, I'll bring the budget.", day: 0, hour: 13, minute: 48
            ),
        ]

        /// The shipping Lens opens its range picker on the fixture's clock and dictations.
        @MainActor static var customRange: NSWindow {
            var state = shipped()
            state.isRangePickerOpen = true
            return window(state)
        }

        // MARK: Sheets and alerts as their own windows (D15)

        @MainActor static var moveToFolderSheet: NSWindow {
            panel(MoveToFolderSheet(folders: folders, noteCount: 2) { _ in }, title: "Move to a Folder")
        }

        /// Two tags on the selection and a partly typed path offering a suggestion.
        @MainActor static var tagsSheet: NSWindow {
            panel(
                TagsSheet(tags: tags, current: [tags[0], tags[2]], initialText: "project/ha") { _ in }, title: "Tags")
        }

        /// New Folder inside Work with the name of a folder already there.
        @MainActor static var newFolderErrorSheet: NSWindow {
            panel(
                FolderNameSheet(
                    title: "New Folder", confirm: "Create", initial: "Clients",
                    siblings: folders.filter { $0.parentID == "folder-work" }, except: nil
                ) { _ in },
                title: "New Folder")
        }

        @MainActor static var renameFolderSheet: NSWindow {
            panel(
                FolderNameSheet(
                    title: "Rename Folder", confirm: "Rename", initial: "Clients",
                    siblings: folders.filter { $0.parentID == "folder-work" }, except: "folder-clients"
                ) { _ in },
                title: "Rename Folder")
        }

        /// Renaming `project/halo/launch` to a path another tag has.
        @MainActor static var renameTagErrorSheet: NSWindow {
            panel(RenameTagSheet(tags: tags, id: "tag-launch", initial: "review") { _ in }, title: "Rename Tag")
        }

        /// Delete Immediately from the library collection uses the same sheet as the Dictations owner.
        @MainActor static var deletingImmediately: LibraryWindowState {
            var state = Self.state(mode: .list)
            state.selection = ["dictation:dictation-1"]
            state.alert = .deleteImmediately(rowIDs: state.selectedDeletableRowIDs)
            return state
        }

        /// Trash asking before Empty Trash, in the window's own destructive confirmation.
        @MainActor static var emptyingTrash: LibraryWindowState {
            var state = state(destination: .section(.trash))
            state.alert = .emptyTrash
            return state
        }

        /// An undoable confirmation as `MainWindowView` words it, in an `NSAlert`'s own window.
        @MainActor static func alert(_ alert: LibraryAlert) -> NSWindow {
            let copy = state().copy(for: alert)
            let panel = NSAlert()
            panel.messageText = copy.title
            panel.informativeText = copy.message ?? ""
            panel.addButton(withTitle: copy.confirm)
            panel.addButton(withTitle: "Cancel")
            panel.layout()
            return panel.window
        }

        /// `content` in a window of its own size with no visible title bar, as a sheet or popover draws it.
        @MainActor private static func panel(_ content: some View, title: String) -> NSWindow {
            let root = content.ignoresSafeArea()
            // The content's own size, measured outside a window. Inside one, the hosting controller would size the
            // window to the content plus the hidden title bar, leaving a band under the sheet.
            let size = NSHostingView(rootView: root).fittingSize
            let hosting = NSHostingController(rootView: root)
            hosting.sizingOptions = []
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = title
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = true
            }
            window.contentViewController = hosting
            window.setContentSize(size)
            return window
        }

        // MARK: Seeds

        private struct Seed {
            let id: String
            let title: String
            let text: String
            let at: Date
            var folder: String? = nil
            var tags: [String] = []
        }

        /// A local wall-clock time on 4 December 2026 plus `day` days.
        private static func local(day: Int, hour: Int, minute: Int) -> Date {
            let components = DateComponents(year: 2026, month: 12, day: 4 + day, hour: hour, minute: minute)
            return calendar.date(from: components)!
        }

        private static func dictation(_ number: Int, _ text: String, day: Int, hour: Int, minute: Int) -> Seed {
            Seed(
                id: "dictation-\(number)", title: "Dictation", text: text,
                at: local(day: day, hour: hour, minute: minute))
        }

        private static func note(
            _ number: Int, _ title: String, day: Int, hour: Int, minute: Int, folder: String? = nil,
            tags: [String] = []
        ) -> Seed {
            Seed(
                id: "note-\(number)", title: title, text: "", at: local(day: day, hour: hour, minute: minute),
                folder: folder, tags: tags)
        }

        private static func trashed(
            _ id: String, _ title: String, day: Int, hour: Int, minute: Int, kind: ItemKind = .note
        ) -> LibraryTrashItem {
            let trashedAt = local(day: day, hour: hour, minute: minute)
            return LibraryTrashItem(
                id: id, title: title, trashedAt: trashedAt, eraseAt: trashedAt.addingTimeInterval(30 * 86_400),
                kind: kind)
        }

        private static let dictationSeeds: [Seed] = [
            dictation(
                1, "Send the pricing deck to Cameron before Friday's call and copy Jon on the thread.", day: 0,
                hour: 6, minute: 12),
            dictation(
                2, "Move the weekly sync to 10:30 so it doesn't collide with the school drop-off.", day: 0, hour: 6,
                minute: 41),
            dictation(
                3, "The bug only shows up when the window is restored from full screen on a second display.",
                day: -1, hour: 16, minute: 5),
            dictation(
                4, "Ask the design team whether the onboarding hallmark should sit on the plate or below it.",
                day: -1, hour: 11, minute: 22),
            dictation(
                5, "Draft reply to Jon: yes to the Thursday slot, and I'll bring the revised budget.", day: -1,
                hour: 9, minute: 3),
            dictation(
                6, "Grocery run tonight: oat milk, lemons, two avocados and coffee filters.", day: -2, hour: 17,
                minute: 48),
            dictation(
                7,
                "Note for the retro: release notes went out late because the changelog lived in three places.\n"
                    + "Next time one file, owned by whoever cuts the release.", day: -2, hour: 10, minute: 15),
            dictation(
                8, "Call the dentist on Monday to move the cleaning to the week of the fifteenth.", day: -3, hour: 8,
                minute: 30),
            dictation(
                9, "Idea for the newsletter: a short piece on why local transcription keeps drafts private.",
                day: -4, hour: 14, minute: 2),
            dictation(
                10, "Follow up with the landlord about the radiator in the back bedroom.", day: -7, hour: 19,
                minute: 10),
            dictation(
                11, "Check whether the January invoice included the extra seats we added in December.", day: -9,
                hour: 13, minute: 37),
            dictation(
                12, "Pick up the dry cleaning and the framed print from the shop on Fifth Street.", day: -14,
                hour: 12, minute: 0),
            dictation(
                13, "Summarize the interview loop feedback for Jon by end of day Wednesday.", day: -17, hour: 15,
                minute: 45),
            dictation(
                14, "Book the venue walkthrough for the offsite, ideally Tuesday afternoon.", day: -24, hour: 10,
                minute: 20),
        ]

        private static let noteSeeds: [Seed] = [
            note(1, "Pricing tiers draft", day: 0, hour: 6, minute: 25, folder: "folder-work", tags: ["tag-pricing"]),
            note(2, "Launch checklist", day: -1, hour: 14, minute: 10, tags: ["tag-launch", "tag-review"]),
            note(
                3, "Customer call: Northwind", day: -1, hour: 10, minute: 0, folder: "folder-clients",
                tags: ["tag-review"]),
            note(4, "Weekly review", day: -2, hour: 16, minute: 30, tags: ["tag-review"]),
            note(5, "Q1 planning", day: -3, hour: 11, minute: 15, folder: "folder-work", tags: ["tag-launch"]),
            note(6, "Client onboarding notes", day: -4, hour: 9, minute: 50, folder: "folder-clients"),
            note(7, "Offsite agenda", day: -6, hour: 15, minute: 5, folder: "folder-work"),
            note(8, "Reading list", day: -8, hour: 20, minute: 40),
            note(9, "Hiring rubric", day: -11, hour: 10, minute: 25, folder: "folder-work"),
            note(
                10, "Budget assumptions", day: -15, hour: 13, minute: 0, folder: "folder-clients",
                tags: ["tag-pricing"]),
            note(11, "Roadmap themes", day: -20, hour: 9, minute: 30, tags: ["tag-launch"]),
            note(12, "Interview questions", day: -27, hour: 11, minute: 45),
        ]

        private static let meetingSeeds: [Seed] = [
            Seed(id: "meeting-1", title: "Design review", text: "", at: local(day: -1, hour: 13, minute: 0)),
            Seed(id: "meeting-2", title: "Northwind kickoff", text: "", at: local(day: -3, hour: 15, minute: 30)),
            Seed(id: "meeting-3", title: "1:1 with Jon", text: "", at: local(day: -8, hour: 10, minute: 0)),
            Seed(id: "meeting-4", title: "Team retro", text: "", at: local(day: -16, hour: 16, minute: 0)),
        ]
    }
#endif
