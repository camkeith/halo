import Foundation
import HaloCore
import HaloUI
import Testing

@testable import Halo

/// Block motion after a reload (add-calendar-views D10, D24): a move by sync slides with `snap`, an arrival or a block
/// that left the range fades over `quick`, Reduce Motion makes each a 120 ms fade, and an unchanged fetch schedules
/// nothing.
@MainActor @Suite struct CalendarMotionTests {
    typealias Harness = CalendarModelHarness

    private static func events() -> [FakeCalendarDatabase.Event] {
        [
            Harness.event("crit", day: 8, hour: 10), Harness.event("lunch", day: 9, hour: 12),
            Harness.event("gym", day: 10, hour: 18),
        ]
    }

    /// Moves "crit", removes "gym", adds "standup" and renames "lunch" in one fetch.
    private static func changeEverything(_ harness: Harness) async {
        harness.database.update(itemID: "crit") {
            $0.fields.start = FakeCalendar.date(8, 14)
            $0.fields.end = FakeCalendar.date(8, 15)
        }
        harness.database.remove(itemID: "gym")
        harness.database.add(Harness.event("standup", day: 9, hour: 9))
        harness.database.update(itemID: "lunch") { $0.fields.title = "Long lunch" }
        harness.refetch()
        #expect(await harness.drawn(["crit", "lunch", "standup"]))
    }

    @Test func movesSnapAndArrivalsAndRemovalsFadeQuick() async throws {
        let harness = Harness(events: Self.events())
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch", "gym"]))
        let before = model.motionGeneration

        await Self.changeEverything(harness)
        #expect(model.motionGeneration == before + 1)
        let motion = model.blockMotion
        #expect(Set(motion.keys) == [Harness.key("crit"), Harness.key("gym"), Harness.key("standup")])
        let moved = try #require(motion[Harness.key("crit")])
        #expect(moved.change == .move && moved.curve == .snap && !moved.fadesOnly)
        #expect(moved.duration == HaloTokens.Motion.snap)
        let arrived = try #require(motion[Harness.key("standup")])
        #expect(arrived.change == .arrive && arrived.curve == .quick && arrived.fadesOnly)
        #expect(arrived.duration == HaloTokens.Motion.quick)
        let left = try #require(motion[Harness.key("gym")])
        #expect(left.change == .leave && left.curve == .quick && left.fadesOnly)
        // A rename redraws in place: no motion.
        #expect(motion[Harness.key("lunch")] == nil)
        #expect(model.occurrences[Harness.key("lunch")]?.title == "Long lunch")
    }

    @Test func reduceMotionMakesEveryChangeA120msFade() async {
        let harness = Harness(events: Self.events())
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch", "gym"]))
        harness.setAccessibility(reduceMotion: true)
        #expect(model.reduceMotion)

        await Self.changeEverything(harness)
        #expect(model.blockMotion.count == 3)
        for motion in model.blockMotion.values {
            #expect(motion.curve == .reduceMotionFade && motion.fadesOnly)
            #expect(motion.duration == 0.12)
        }
    }

    @Test func anUnchangedFetchSchedulesNoAnimation() async {
        let harness = Harness(events: Self.events())
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch", "gym"]))
        let generation = model.motionGeneration
        let motion = model.blockMotion

        await harness.refetchAndSettle()
        model.reload()
        #expect(model.motionGeneration == generation)
        #expect(model.blockMotion == motion)
    }

    @Test func aPeriodChangeIsNotBlockMotion() async {
        let harness = Harness(events: Self.events())
        let model = harness.model
        #expect(await harness.drawn(["crit", "lunch", "gym"]))
        let generation = model.motionGeneration
        let month = DateInterval(start: FakeCalendar.date(1), end: FakeCalendar.date(1, month: 13))
        model.show(CalendarPeriod(view: .month, interval: month))
        #expect(model.motionGeneration == generation)
    }
}
