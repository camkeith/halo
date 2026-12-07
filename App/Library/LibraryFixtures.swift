#if DEBUG
    import Foundation
    import HaloData
    import HaloUI

    /// Fixed library states for whole-window snapshots and hosted tests (add-library-views D15): a fixed instant,
    /// time zone and locale, 30 items across three kinds with distinct dictation text, two nested folders, a
    /// three-level tag tree and four trashed notes. Windows built from it show this data only, never the user's.
    enum LibraryFixtures {
        /// 2026-12-04T15:00:00Z: Friday 4 December, 7:00 in Los Angeles.
        static let now = Date(timeIntervalSince1970: 1_796_396_400)

        static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
            calendar.locale = Locale(identifier: "en_US")
            return calendar
        }()

        /// Every section this change can show: what `add-notes-editor` turns on.
        static let registry = LibrarySectionRegistry(shipped: [.home, .notes, .dictations, .folders, .tags, .trash])

        /// What users get in this build: Home and Dictations.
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
                LibraryItem(id: seed.id, title: seed.title, createdAt: seed.at, kind: .meeting)
            },
            notes: noteSeeds.map { seed in
                LibraryItem(
                    id: seed.id, title: seed.title, createdAt: seed.at, kind: .note, folderID: seed.folder,
                    tagIDs: seed.tags)
            },
            dictations: dictationSeeds.map { seed in
                LibraryItem(
                    id: seed.id, title: "Dictation", createdAt: seed.at, kind: .dictation,
                    preview: seed.text.split(separator: "\n").first.map(String.init))
            },
            folders: folders, tags: tags)

        static let trash: [LibraryTrashItem] = [
            trashed("trash-1", "Old roadmap", day: 3, hour: 16, minute: 20),
            trashed("trash-2", "Scratch ideas", day: 1, hour: 9, minute: 5),
            trashed("trash-3", "Draft announcement", day: -10, hour: 11, minute: 40),
            trashed("trash-4", "Untitled", day: -25, hour: 14, minute: 0),
        ]

        /// A ready window state on `destination` in `mode`, with the fixture library and the footer naming the
        /// installed model.
        @MainActor static func state(
            registry: LibrarySectionRegistry = registry, destination: LibraryDestination = .section(.home),
            mode: LibraryViewMode = .timeline, period: CalendarGrid.Period = .month
        ) -> LibraryWindowState {
            var state = LibraryWindowState(
                registry: registry, snapshot: snapshot, trash: registry.showsNoteActions ? trash : [],
                destination: destination, modes: [destination.section: mode], calendarPeriod: period,
                searchHints: SearchQuery.hints(visibleKinds: LibraryWindowModel.scopes(registry.visibleKinds)),
                footer: LibraryFooter(modelName: "Parakeet Ultra"), texts: texts, calendar: calendar,
                fixedNow: now)
            if !registry.showsNoteActions {
                state.snapshot.folders = []
                state.snapshot.tags = []
            }
            return state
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

        private static func trashed(_ id: String, _ title: String, day: Int, hour: Int, minute: Int)
            -> LibraryTrashItem
        {
            let trashedAt = local(day: -day, hour: hour, minute: minute)
            return LibraryTrashItem(
                id: id, title: title, trashedAt: trashedAt, eraseAt: trashedAt.addingTimeInterval(30 * 86_400))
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
