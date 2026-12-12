import AppKit
import Foundation
import HaloCore
import HaloUI
import SwiftUI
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

    @Test(arguments: [false, true])
    func theMountedWeekUsesTheMoveTransaction(reduceMotion: Bool) async throws {
        let key = Harness.key("crit")
        let renamed = Harness.key("lunch")
        let harness = Harness(events: Self.events())
        let model = harness.model
        try #require(await harness.drawn(["crit", "lunch", "gym"]))
        harness.setAccessibility(reduceMotion: reduceMotion)
        model.scrollAnchor.minute = 8 * 60
        model.selection = .event(key)
        var frames: [OccurrenceKey: CGRect] = [:]
        var animations: [OccurrenceKey: Set<Animation>] = [:]
        var faceAnimations: [OccurrenceKey: Set<Animation>] = [:]
        let host = NSHostingView(
            rootView: CalendarDayWeekView(
                model: model, settings: CalendarSettings(), calendar: .current,
                now: FakeCalendar.date(9, 11), isFocused: true
            )
            .environment(\.calendarBlockLayout) { frames[$0] = $1 }
            .environment(\.calendarBlockTransaction) { key, transaction, faceOnly in
                if faceOnly {
                    if let animation = transaction.animation { faceAnimations[key, default: []].insert(animation) }
                    return
                }
                if let animation = transaction.animation { animations[key, default: []].insert(animation) }
            })
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return frames[key] != nil && frames[renamed] != nil
            })
        let before = try #require(frames[key])
        let renameFrame = frames[renamed]
        let offset = model.stripPosition
        animations.removeAll()
        faceAnimations.removeAll()
        harness.database.update(itemID: "crit") {
            $0.fields.start = FakeCalendar.date(8, 14)
            $0.fields.end = FakeCalendar.date(8, 16)
        }
        harness.database.update(itemID: "lunch") { $0.fields.title = "Long lunch" }
        harness.refetch()
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return frames[key]?.minY != before.minY && model.occurrences[renamed]?.title == "Long lunch"
            })
        let after = try #require(frames[key])
        #expect(after.minY > before.minY && after.height > before.height)
        #expect(frames[renamed] == renameFrame)
        let move = try #require(model.blockMotion[key])
        if reduceMotion {
            #expect(faceAnimations[key] == [move.animation])
            #expect(animations[key] == nil)
        } else {
            #expect(animations[key] == [move.animation])
            #expect(faceAnimations[key] == nil)
        }
        #expect(animations[renamed] == nil)
        #expect(faceAnimations[renamed] == nil)
        #expect(model.selection == .event(key))
        #expect(model.scrollAnchor.minute == 8 * 60)
        #expect(model.stripPosition == offset)
    }

    @Test(arguments: [false, true])
    func theMountedWeekFadesOnlyArrivalsAndRemovals(reduceMotion: Bool) async throws {
        let kept = Harness.key("lunch")
        let leaving = Harness.key("gym")
        let arriving = Harness.key("standup")
        let harness = Harness(events: Self.events())
        let model = harness.model
        try #require(await harness.drawn(["crit", "lunch", "gym"]))
        harness.setAccessibility(reduceMotion: reduceMotion)
        model.selection = .event(kept)
        var frames: [OccurrenceKey: CGRect] = [:]
        var geometryAnimations: Set<OccurrenceKey> = []
        var faceAnimations: [OccurrenceKey: Set<Animation>] = [:]
        let host = NSHostingView(
            rootView: CalendarDayWeekView(
                model: model, settings: CalendarSettings(), calendar: .current,
                now: FakeCalendar.date(9, 11), isFocused: true,
                scrollRequest: CalendarScrollRequest(minute: 8 * 60, id: 0)
            )
            .environment(\.calendarBlockLayout) { frames[$0] = $1 }
            .environment(\.calendarBlockTransaction) { key, transaction, faceOnly in
                guard let animation = transaction.animation else { return }
                if faceOnly {
                    faceAnimations[key, default: []].insert(animation)
                } else {
                    geometryAnimations.insert(key)
                }
            })
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 640)
        try #require(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return frames[kept] != nil && frames[leaving] != nil
            })
        let scroll = try #require(findStrip(in: host))
        let y = scroll.contentView.bounds.minY
        let offset = model.stripPosition
        let keptFrame = frames[kept]
        #expect(faceAnimations.isEmpty)
        harness.database.remove(itemID: "gym")
        harness.database.add(Harness.event("standup", day: 9, hour: 7))
        harness.refetch()
        try #require(await harness.drawn(["crit", "lunch", "standup"]))
        #expect(
            await eventually {
                host.layoutSubtreeIfNeeded()
                return frames[arriving] != nil && faceAnimations[arriving] != nil && faceAnimations[leaving] != nil
            })
        let arrival = try #require(model.blockMotion[arriving])
        let removal = try #require(model.blockMotion[leaving])
        #expect(faceAnimations == [arriving: [arrival.animation], leaving: [removal.animation]])
        #expect(geometryAnimations.isEmpty)
        #expect(frames[kept] == keptFrame)
        #expect(model.selection == .event(kept))
        #expect(scroll.contentView.bounds.minY == y)
        #expect(model.stripPosition == offset)
    }

    private func findStrip(in view: NSView) -> DayStripScrollView? {
        if let strip = view as? DayStripScrollView { return strip }
        return view.subviews.lazy.compactMap { findStrip(in: $0) }.first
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
