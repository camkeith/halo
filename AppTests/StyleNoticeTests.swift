import Foundation
import HaloCore
import HaloData
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Learned habits of writing style from the store to the notice (add-writing-styles-and-languages D8): a habit is said
/// once, Undo makes the earlier style the owner's choice, and nothing brings an undone habit back by itself.
@Suite(.serialized) @MainActor struct StyleNoticeTests {
    @MainActor final class Fixture {
        let library: TemporaryStore
        let cleanup = SettingsFixtures.cleanup()
        private(set) var store: PersonalizationStore!
        private(set) var notice: StyleNotice!
        var toasts: [NoticeCenter.FeatureToast] = []
        var retired: [String] = []
        var shown: [WritingKind] = []
        var lines: [String] = []

        init() async throws {
            library = try await TemporaryStore()
            notice = StyleNotice(
                StyleNotice.Dependencies(
                    cleanup: cleanup, store: { [unowned self] in store },
                    post: { [unowned self] in toasts.append($0) }, retire: { [unowned self] in retired.append($0) },
                    show: { [unowned self] in shown.append($0) }, log: { [unowned self] in lines.append($0) }))
            let habits: StyleNotice = self.notice
            store = PersonalizationStore(
                backend: library.store,
                hooks: PersonalizationStore.Hooks(
                    publish: { _ in }, prepareBoosting: { _ in },
                    habits: { habits.publish($0, announces: $1) }, log: { _ in }))
        }

        static let keep = StyleSign(trait: .finalPeriod, value: .keep)

        /// The owner puts the period back in Slack on `days` days before today, oldest first.
        func putBackPeriods(daysAgo days: [Int], sign: StyleSign = Fixture.keep) async {
            for day in days {
                await store.styleSigns(
                    [sign], kind: .workChat, source: .field, from: .notKept,
                    at: Date().addingTimeInterval(-86_400 * Double(day)))
            }
        }

        func signs() async throws -> Int { try await library.store.writingSigns().count }
    }

    @Test func everyChangeHasItsSentence() {
        func message(_ kind: WritingKind, _ trait: StyleTrait, _ period: FinalPeriod, _ lowercase: Bool) -> String? {
            StyleNotice.message(
                kind, trait, WritingStyle(preset: .standard, finalPeriod: period, lowercase: lowercase))
        }
        #expect(
            message(.personal, .finalPeriod, .never, false)
                == "Halo will leave out the final period in personal messages.")
        #expect(message(.workChat, .finalPeriod, .keep, false) == "Halo will keep the final period in work chat.")
        #expect(message(.workChat, .finalPeriod, .longer, false) == nil)
        #expect(
            message(.personal, .lowercase, .never, true)
                == "Halo will start sentences in lowercase in personal messages.")
        #expect(
            message(.email, .lowercase, .keep, false) == "Halo will start sentences with a capital in email.")
    }

    @Test func aHabitIsSaidOnceAndUsed() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        await fixture.putBackPeriods(daysAgo: [1, 1])
        #expect(fixture.toasts.isEmpty)
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .longer)
        await fixture.putBackPeriods(daysAgo: [0])
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .keep)
        let toast = try #require(fixture.toasts.first)
        #expect(toast.key == "style.workChat.finalPeriod")
        #expect(toast.title == "Halo will keep the final period in work chat.")
        #expect(toast.primary?.title == "Undo" && toast.secondary?.title == "Show")
        // One more edit of the same kind changes nothing, so nothing is said again.
        await fixture.putBackPeriods(daysAgo: [0])
        #expect(fixture.toasts.count == 1)
        #expect(fixture.lines == ["style habit kind=workChat trait=finalPeriod value=keep"])
        #expect(toast.secondary?.perform() == true)
        #expect(fixture.shown == [.workChat])
    }

    @Test func oneBusyDayAndTextLeftAloneSayNothing() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        await fixture.putBackPeriods(daysAgo: [0, 0, 0, 0, 0])
        await fixture.putBackPeriods(
            daysAgo: [5, 4, 3, 2, 1], sign: StyleSign(trait: .lowercase, value: .off))
        #expect(fixture.toasts.isEmpty)
        #expect(fixture.cleanup.writingStyle(for: .workChat) == .defaults(for: .workChat))
    }

    @Test func undoMakesTheEarlierStyleTheOwnersAndForgetsTheSigns() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        await fixture.putBackPeriods(daysAgo: [1, 1, 0])
        let toast = try #require(fixture.toasts.first)
        #expect(toast.primary?.perform() == true)
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(fixture.cleanup.choice(for: .workChat) == StyleChoice(finalPeriod: .longer))
        #expect(await eventuallyAsync { (try? await fixture.signs()) == 0 })
        #expect(await eventually { fixture.cleanup.habits.isEmpty })
        // A second press finds no habit to undo.
        #expect(toast.primary?.perform() == false)
        // Five more edits of the same kind: a trait the owner set collects no signs.
        var reported = 0
        fixture.cleanup.onStyleSigns = { _, _, _ in reported += 1 }
        let style = InsertedStyle(
            kind: .workChat, style: fixture.cleanup.writingStyle(for: .workChat), language: .en)
        for _ in 0..<5 {
            fixture.cleanup.reportStyle(
                of: UUID(), inserted: "Jon has the deck", edited: "Jon has the deck.", style: style)
        }
        #expect(reported == 0)
        // Nor right after Reset Settings, because its evidence is gone.
        fixture.cleanup.resetCleanup()
        await fixture.store.refreshHabits(announces: false)
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(fixture.toasts.count == 1)
    }

    @Test func undoFromTheSheetGoesBackToTheDefault() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        await fixture.putBackPeriods(daysAgo: [1, 1, 0])
        #expect(fixture.notice.undo(.workChat, .finalPeriod))
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(fixture.retired.contains("style.workChat.finalPeriod"))
        #expect(!fixture.notice.undo(.workChat, .finalPeriod))
        #expect(!fixture.notice.undo(.email, .lowercase))
    }

    @Test func openingTheLibraryUsesAHabitWithoutANotice() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        for day in [1, 1, 0] {
            try await fixture.library.store.recordWritingSigns(
                [Fixture.keep], kind: .workChat, source: .field, from: .notKept,
                at: Date().addingTimeInterval(-86_400 * Double(day)))
        }
        await fixture.store.refreshHabits(announces: false)
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .keep)
        #expect(fixture.toasts.isEmpty)
    }

    @Test func restoreDefaultsForgetsTheKindsSignsAndLeavesTheOthers() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        await fixture.putBackPeriods(daysAgo: [1, 1, 0])
        await fixture.store.styleSigns([Fixture.keep], kind: .personal, source: .field, from: .notKept)
        fixture.cleanup.setLowercase(true, for: .workChat)
        fixture.notice.restoreDefaults(.workChat)
        #expect(!fixture.cleanup.isCustomized(.workChat))
        #expect(await eventuallyAsync { (try? await fixture.signs()) == 1 })
        #expect(await eventually { fixture.cleanup.writingStyle(for: .workChat) == .defaults(for: .workChat) })
    }

    /// Deleting every dictation behind a habit ends it, and its toast goes.
    @Test func deletingTheEvidenceEndsTheHabit() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        var ids: [String] = []
        for day in [1, 1, 0] {
            let id = UUID()
            try await fixture.library.store.beginDictationJournal(
                id: id, createdAt: Date(), language: "en", mode: nil, appName: nil, bundleID: nil, expiresAt: nil,
                audioExpiresAt: nil)
            try await fixture.library.store.finishDictationJournal(
                id: id,
                text: DictationTextFields(
                    rawText: "on my way", engine: "parakeetUltra", language: "en", audioMilliseconds: nil,
                    decodeMilliseconds: nil))
            ids.append(DictationHistory.key(id))
            await fixture.store.styleSigns(
                [Fixture.keep], kind: .workChat, source: .field, from: .dictation(DictationHistory.key(id)),
                at: Date().addingTimeInterval(-86_400 * Double(day)))
        }
        #expect(fixture.toasts.count == 1)
        for id in ids { try await fixture.library.store.deleteDictation(id: id) }
        let (changes, continuation) = AsyncStream.makeStream(of: DictationHistoryChange.self)
        continuation.yield(.removed(id: ids[0]))
        continuation.finish()
        await fixture.store.follow(changes)
        #expect(fixture.cleanup.writingStyle(for: .workChat).finalPeriod == .longer)
        #expect(fixture.retired == ["style.workChat.finalPeriod"])
    }

    /// The controller's report reaches the library with the dictation it came from, or without one when history did
    /// not keep it.
    @Test func theSnapshotStoresSignsForTheDictationTheyCameFrom() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        let snapshot = PersonalizationSnapshot(commonWords: rareWords(), language: { .en })
        #expect(snapshot.styleSigns([Fixture.keep], kind: .email, from: UUID()) == nil)
        snapshot.store = fixture.store
        let sink = snapshot.sink(wrapping: .none)
        let id = UUID()
        sink.began(
            DictationHistoryStart(
                id: id, startedAt: Date(), mode: .pushToTalk, language: .en, appName: nil, bundleID: nil))
        await snapshot.styleSigns([Fixture.keep], kind: .email, from: id)?.value
        #expect(try await fixture.signs() == 1)
        // One history kept and that is not in the library was deleted: it teaches nothing.
        await snapshot.styleSigns([Fixture.keep], kind: .email, from: UUID())?.value
        #expect(try await fixture.signs() == 1)
    }

    /// The sheet's evidence line comes from the habit in use, and the owner's choice takes it away.
    @Test func theSettingsRowShowsTheEvidence() async throws {
        let fixture = try await Fixture()
        defer { fixture.library.remove() }
        func row() -> WritingStyleRowsState.Row? {
            let inputs = SettingsInputs(
                settings: SettingsFixtures.settings(), report: OnboardingFixtures.granted,
                environment: SettingsFixtures.environment, cleanup: fixture.cleanup, apps: .fixed([]))
            return SettingsInputs.makeState(inputs, locale: Locale(identifier: "en_US")).writingStyle.row(.workChat)
        }
        #expect(row()?.learned.isEmpty == true && row()?.canRestore == false)
        // One sign is no habit yet, and Restore Defaults can already forget it.
        await fixture.putBackPeriods(daysAgo: [1])
        #expect(row()?.learned.isEmpty == true && row()?.canRestore == true)
        await fixture.putBackPeriods(daysAgo: [1, 0])
        #expect(row()?.learned(.finalPeriod)?.line == "Learned from 3 of the last 3 dictations Halo could check")
        #expect(row()?.finalPeriod == .keep)
        fixture.cleanup.setFinalPeriod(.never, for: .workChat)
        #expect(row()?.learned.isEmpty == true)
    }
}
