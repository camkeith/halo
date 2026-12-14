#if DEBUG
    import AppKit
    import HaloData
    import HaloUI
    import SwiftUI

    /// Fixed library states for whole-window snapshots and hosted tests (add-library-views D15): a fixed instant,
    /// time zone and locale, 30 items across three kinds with distinct dictation text, two nested folders, a
    /// three-level tag tree, four trashed notes and two trashed meetings. Windows built from it show this data only,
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

        /// What users get in this build: Home, Meetings, Dictations and Trash.
        static let shipping = LibrarySectionRegistry.shipping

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
        ]

        /// A ready window state on `destination` in `mode`, with the fixture library and the footer naming the
        /// installed model. Dictations is owned by history, as in the live window (`LibraryOwnerViews.sections`);
        /// its screens are the `dictations-*` entries, drawn through `LibraryOwnerViews.fixed`.
        @MainActor static func state(
            registry: LibrarySectionRegistry = registry, destination: LibraryDestination = .section(.home),
            mode: LibraryViewMode = .timeline, period: CalendarGrid.Period = .month
        ) -> LibraryWindowState {
            var state = LibraryWindowState(
                registry: registry, snapshot: snapshot,
                trash: registry.shipped.contains(.trash)
                    ? trash.filter { registry.visibleKinds.contains($0.kind) } : [],
                destination: destination, modes: [destination.section: mode], calendarPeriod: period,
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
            _ destination: LibraryDestination = .section(.home), mode: LibraryViewMode = .timeline,
            period: CalendarGrid.Period = .month
        ) -> LibraryWindowState {
            state(registry: shipping, destination: destination, mode: mode, period: period)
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

        /// What the store's `snippet()` returns: about 12 words around the first whole-word, case-insensitive
        /// `word`, the match between the excerpt markers and an ellipsis where the text goes on.
        private static func marked(_ text: String, _ word: String) -> String {
            guard let found = wordRange(word, in: text) else { return text }
            let marked =
                String(text[..<found.lowerBound]) + String(Excerpt.matchStart) + String(text[found])
                + String(Excerpt.matchEnd) + String(text[found.upperBound...])
            let words = marked.split(whereSeparator: \.isWhitespace)
            let hit = words.firstIndex { $0.contains(Excerpt.matchStart) } ?? 0
            let start = max(0, min(hit - 4, words.count - 12))
            let end = min(words.count, start + 12)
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

        // MARK: Sheets, the Custom popover and alerts as their own windows (D15)

        @MainActor static var customRange: NSWindow {
            panel(
                CustomRangePopover(
                    initial: CustomRange(from: local(day: -5, hour: 12, minute: 0), to: now), calendar: calendar
                ) { _ in },
                title: "Custom range")
        }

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

        /// The confirmation as `MainWindowView` words it, in an `NSAlert`'s own window.
        @MainActor static func alert(_ alert: LibraryAlert) -> NSWindow {
            let copy = state().copy(for: alert)
            let panel = NSAlert()
            panel.messageText = copy.title
            panel.informativeText = copy.message ?? ""
            panel.addButton(withTitle: copy.confirm).hasDestructiveAction = copy.isDestructive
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
                1, "Send the pricing deck to Ana before Friday's call and copy Marcus on the thread.", day: 0,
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
                5, "Draft reply to Priya: yes to the Thursday slot, and I'll bring the revised budget.", day: -1,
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
                13, "Summarize the interview loop feedback for Jordan by end of day Wednesday.", day: -17, hour: 15,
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
            Seed(id: "meeting-3", title: "1:1 with Priya", text: "", at: local(day: -8, hour: 10, minute: 0)),
            Seed(id: "meeting-4", title: "Team retro", text: "", at: local(day: -16, hour: 16, minute: 0)),
        ]
    }
#endif
