import Foundation
import HaloData
import HaloNotes
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// A dictation with no text field also goes into today's note (add-notes-editor D16, D17), with the notice naming
/// where the words went, computed before it shows.
@Suite @MainActor struct TodayDictationTests {
    static let noField = DictationOutcome.failed(.copiedInstead(.noTextField, appName: nil))

    /// The Today service over the rig; `open` false is a locked library.
    private func today(_ rig: NotesRig, keeps: Bool = true, open: Bool = true) -> TodayDictation {
        TodayDictation(
            settings: rig.settings, coordinator: { open ? rig.coordinator : nil }, keepsDictations: { keeps })
    }

    private func todayBody(_ rig: NotesRig) async throws -> String? {
        guard let id = try await rig.store.dailyNoteID(for: "2026-12-07") else { return nil }
        return try await rig.body(id)
    }

    @Test func savedToBoth() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = today(rig)

        let destinations = today.destinations()
        #expect(destinations == [.dictations, .today])
        let notice = NoticeCatalog.noField(savedTo: destinations)
        #expect(notice.detail == "Saved to Dictations and Today.")
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)

        #expect(try await todayBody(rig)?.hasSuffix("- 2:02 PM call the bank\n") == true)
        #expect(today.destinations() == [.dictations, .today])
        // Open shows the Today note.
        #expect(notice.action?.effect == .openToday)
        #expect(today.todayNoteID == (try await rig.store.dailyNoteID(for: "2026-12-07")))
        #expect(NoticeCatalog.noField(savedTo: .dictations).action?.effect == .openLastDictation)
    }

    /// Open Today after midnight shows the note that got the words, not a new empty daily note; a dictation that
    /// starts forgets it, and with no dictated note it falls back to today's note.
    @Test func openTodayAfterMidnightShowsTheDictatedNote() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 23, 59))
        defer { rig.close() }
        let today = today(rig)
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        let dictated = try #require(try await rig.store.dailyNoteID(for: "2026-12-07"))

        rig.instant = NotesRig.day(8, 0, 1)
        #expect(try await today.noteToOpen() == dictated)
        #expect(try await rig.store.dailyNoteID(for: "2026-12-08") == nil)

        today.dictationStarted()
        let fallback = try await today.noteToOpen()
        #expect(fallback != nil)
        #expect(fallback == (try await rig.store.dailyNoteID(for: "2026-12-08")))
    }

    /// The time follows the Mac's hour cycle (CLOCK TIMES): "2:02 PM" for en_US above, "14:02" for a 24-hour locale.
    @Test(arguments: ["en_GB", "en_US@hours=h23"]) func twentyFourHourLocale(_ identifier: String) async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        rig.coordinator.days = DailyNoteCalendar(calendar: .current, locale: Locale(identifier: identifier))
        await today(rig).settled(Self.noField, text: "call the bank", at: rig.instant)
        #expect(try await todayBody(rig)?.hasSuffix("- 14:02 call the bank\n") == true)
    }

    @Test func settingOff() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        rig.settings.dictationToToday = false
        let today = today(rig)

        #expect(today.destinations() == [.dictations])
        #expect(NoticeCatalog.noField(savedTo: today.destinations()).detail?.contains("Today") == false)
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        #expect(try await todayBody(rig) == nil)
    }

    @Test func dontKeepDictations() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        rig.history.keep = .off
        let today = today(rig, keeps: false)

        #expect(!rig.settings.dictationToToday)
        #expect(today.destinations() == [])
        #expect(NoticeCatalog.noField(savedTo: today.destinations()) == NoticeCatalog.d3())
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        #expect(try await todayBody(rig) == nil)

        rig.settings.dictationToToday = true
        #expect(today.destinations() == [.today])
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        #expect(try await todayBody(rig)?.hasSuffix("- 2:02 PM call the bank\n") == true)
    }

    @Test func libraryLocked() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = today(rig, open: false)

        #expect(today.destinations() == [.dictations])
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        #expect(try await todayBody(rig) == nil)
        #expect(today.todayNoteID == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func unconfirmedRecoveryPreservesCopyAndDictationHistory(keeps: Bool, existingDailyNote: Bool) async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let original = existingDailyNote ? try await rig.coordinator.openToday() : nil
        let initialBody = try await todayBody(rig)
        let today = today(rig, keeps: keeps)
        let copiedDestination: NoFieldDestinations = keeps ? .dictations : []
        #expect(today.destinations().contains(.today))

        rig.coordinator.canWriteNotes = { false }
        rig.coordinator.verifyRecovery = {
            Issue.record("Dictation must not present the recovery sheet")
            return false
        }
        var changes = 0
        today.destinationsChanged = { changes += 1 }
        #expect(today.destinations() == copiedDestination)
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)
        await #expect(throws: StoreError.recoveryRequired) {
            try await rig.coordinator.appendToToday(text: "call the bank", at: rig.instant)
        }
        #expect(changes == 1)
        #expect(today.todayNoteID == nil)
        #expect(try await rig.store.dailyNoteID(for: "2026-12-07") == original)
        #expect(try await todayBody(rig) == initialBody)
    }

    @Test func appendFailsAfterTheNotice() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = today(rig)
        var redrawn = 0
        today.destinationsChanged = { redrawn += 1 }
        #expect(today.destinations() == [.dictations, .today])

        await rig.store.close()
        await today.settled(Self.noField, text: "call the bank", at: rig.instant)

        #expect(redrawn == 1)
        #expect(today.destinations() == [.dictations])
        #expect(NoticeCatalog.noField(savedTo: today.destinations()) == NoticeCatalog.d2())
        // The next dictation names Today again.
        today.dictationStarted()
        #expect(today.destinations() == [.dictations, .today])
    }

    @Test func multiLineDictation() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = today(rig)

        await today.settled(Self.noField, text: "first line\nsecond line", at: rig.instant)

        #expect(try await todayBody(rig)?.hasSuffix("- 2:02 PM first line\n  second line\n") == true)
    }

    @Test func otherOutcomesAndEmptyTextChangeNothing() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 14, 2))
        defer { rig.close() }
        let today = today(rig)

        await today.settled(.inserted(.verified), text: "typed", at: rig.instant)
        await today.settled(.failed(.copiedInstead(.couldNotType, appName: "Notes")), text: "typed", at: rig.instant)
        await today.settled(Self.noField, text: "  \n", at: rig.instant)
        await today.settled(Self.noField, text: nil, at: rig.instant)

        #expect(try await todayBody(rig) == nil)
    }

    @Test func firstCommandTOfTheDay() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 8, 30))
        defer { rig.close() }
        let template = try await rig.store.createNote(
            title: "Daily", body: "# {{title}}\n\n## Tasks\n", isTemplate: true, at: rig.instant)
        rig.settings.dailyTemplateID = template

        let id = try await rig.coordinator.openToday()

        let record = try #require(try await rig.store.noteRecord(id: id))
        #expect(record.title == "2026-12-07")
        #expect(record.body == "# 2026-12-07\n\n## Tasks\n")
        #expect(record.dailyDate == "2026-12-07")
    }

    @Test func formatChangedLater() async throws {
        let rig = try await NotesRig(now: NotesRig.day(7, 8, 30))
        defer { rig.close() }
        let first = try await rig.coordinator.openToday()

        rig.settings.dailyTitleFormat = "dddd D MMM"
        #expect(
            rig.coordinator.days.title(rig.instant, format: rig.settings.effectiveDailyTitleFormat) == "Monday 7 Dec")
        let second = try await rig.coordinator.openToday()

        #expect(second == first)
        #expect(try await rig.store.noteRecord(id: second)?.title == "2026-12-07")
        #expect(try await rig.store.libraryRows(.note).count == 1)
    }
}
