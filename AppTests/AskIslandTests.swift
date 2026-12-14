import Foundation
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// Ask on the notch (add-ask D22, D25): the working ring after 30 s beside the closed notch only, and the dial's
/// Quick Ask control. The answer itself is an app toast, which the notch cues like every toast.
@Suite @MainActor struct AskIslandTests {
    @Test func ringShowsOnlyAfterThirtySecondsBesideTheClosedIdleNotch() {
        let start = Date(timeIntervalSince1970: 1_000)
        func shows(
            _ seconds: TimeInterval, surface: HaloSurface = .island, hide: CaptureHideState = .shown,
            locked: Bool = false, state: DictationState = .idle, closed: Bool = true
        ) -> Bool {
            AskRingPresenter.shows(
                busySince: start, now: start.addingTimeInterval(seconds), surface: surface, hide: hide,
                locked: locked, state: state, notchClosed: closed)
        }
        #expect(!shows(29))
        #expect(shows(30))
        #expect(!shows(45, surface: .floatingBar))
        #expect(!shows(45, hide: .hiddenForOneHour))
        #expect(!shows(45, locked: true))
        #expect(!shows(45, state: .listening(.handsFree, sessionID: UUID())))
        // A dial, a notice or a hover shape draws over the housing: the ring steps aside.
        #expect(!shows(45, closed: false))
        #expect(
            !AskRingPresenter.shows(
                busySince: nil, now: start, surface: .island, hide: .shown, locked: false, state: .idle,
                notchClosed: true))
    }

    @Test func ringClockStartsAtTheFirstWorkAndStopsWhenNoneIsLeft() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let ring = AskRingPresenter(now: { clock })
        ring.setActivity(["a": .waitingForModel])
        #expect(ring.busySince == clock)
        clock = clock.addingTimeInterval(10)
        ring.setActivity(["a": .writing(since: clock), "b": .waitingForModel])
        #expect(ring.busySince == Date(timeIntervalSince1970: 1_000))
        ring.setActivity([:])
        #expect(ring.busySince == nil)
        #expect(!ring.isShown)
    }

    @Test func dialOffersQuickAskOnlyAtRestWhenAskRuns() {
        let off = DialCatalog.slots(for: DialInputs())
        #expect(!off.contains { $0?.id == .quickAsk })
        let on = DialCatalog.slots(for: DialInputs(quickAsk: .init(chord: "⌃⌘K")))
        let ask = on.compactMap { $0 }.first { $0.id == .quickAsk }
        #expect(ask?.label == "Quick Ask")
        #expect(ask?.chord == "⌃⌘K")
        #expect(ask?.action == .openQuickAsk)
        let unregistered = DialCatalog.slots(for: DialInputs(quickAsk: .init(chord: nil)))
        #expect(unregistered.compactMap { $0 }.first { $0.id == .quickAsk }?.chord == nil)
        // The capturing dial never offers Quick Ask.
        let capturing = DialCatalog.slots(
            for: DialInputs(layout: .capturing(pushToTalk: false, paused: false), quickAsk: .init(chord: "⌃⌘K")))
        #expect(!capturing.contains { $0?.id == .quickAsk })
        #expect(DialCatalog.menuTitle(.quickAsk) == "Ask Halo…")
    }
}

/// Every Ask status menu row has a notch rendition, or a reason it has none (add-ask D22).
@Suite @MainActor struct AskNotchParityTests {
    enum Rendition: Equatable {
        case island(String)
        case excluded(String)
    }

    /// Ask's status menu rows, by the title they start with.
    static let menuRows = ["Ask Halo…", "Continue: ", "Writing in "]

    static func rendition(menuRow row: String) -> Rendition? {
        switch row {
        case "Ask Halo…": .island("dial control quickAsk")
        case "Writing in ": .island("AskWorkingRing")
        case "Continue: ": .excluded("Quick Ask's own reopen; the island has no chat history surface")
        default: nil
        }
    }

    @Test func everyAskMenuRowHasARenditionOrAReason() {
        for row in Self.menuRows {
            #expect(Self.rendition(menuRow: row) != nil, "no island rendition or exclusion for \(row)")
        }
        #expect(DialCatalog.menuTitle(.quickAsk) == Self.menuRows[0])
        #expect(StatusItemController.Menu.askRunningTitle(["a": .waitingForModel])?.hasPrefix("1 chat") == true)
        #expect(
            StatusItemController.Menu.askRunningTitle(["a": .writing(since: .now)])?.hasPrefix("Writing in ") == true)
    }
}
