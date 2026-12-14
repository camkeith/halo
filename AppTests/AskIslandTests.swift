import Foundation
import HaloUI
import Testing

@testable import Halo

/// Ask on the notch (add-ask D22): the answer-ready notice, the working ring after 30 s at rest only, and the dial's
/// Quick Ask control.
@Suite @MainActor struct AskIslandTests {
    @Test func answerReadyEntersTheNoticeOnlyFromRest() {
        var resting = IslandMachine()
        _ = resting.handle(.askReady)
        #expect(resting.capture == .fault(.askReady))

        var listening = IslandMachine()
        _ = listening.handle(
            .hotkey(modelCold: false, microphoneReady: true, accessibilityTrusted: true, appName: nil))
        let before = listening.capture
        _ = listening.handle(.askReady)
        #expect(listening.capture == before)
    }

    @Test func ringShowsOnlyAfterThirtySecondsAtRest() {
        let start = Date(timeIntervalSince1970: 1_000)
        func shows(
            _ seconds: TimeInterval, capture: IslandCapture = .rest, reveal: IslandReveal = .closed, idle: Bool = true
        )
            -> Bool
        {
            IslandHost.showsAskRing(
                busySince: start, now: start.addingTimeInterval(seconds), capture: capture, reveal: reveal,
                dictationIdle: idle)
        }
        #expect(!shows(29))
        #expect(shows(30))
        // A hotkey press moves the machine off rest, and the same update hides the ring.
        #expect(!shows(45, capture: .listening))
        #expect(!shows(45, capture: .warming))
        #expect(!shows(45, idle: false))
        #expect(!shows(45, reveal: .open))
        #expect(!shows(45, reveal: .notice))
        #expect(
            !IslandHost.showsAskRing(
                busySince: nil, now: start, capture: .rest, reveal: .closed, dictationIdle: true))
    }

    @Test func dialOffersQuickAskOnlyWhenAskRuns() {
        let off = DialModel()
        #expect(!off.controls.contains { $0.id == "ask" })
        let on = DialModel(quickAskAvailable: true, quickAskChord: "⌃⌘K")
        let ask = on.controls.first { $0.id == "ask" }
        #expect(ask?.help == "Quick Ask, ⌃⌘K")
        let unregistered = DialModel(quickAskAvailable: true)
        #expect(unregistered.controls.first { $0.id == "ask" }?.help == "Quick Ask")
        // The capturing dial never offers Quick Ask.
        #expect(!DialModel(layout: .capturing, quickAskAvailable: true).controls.contains { $0.id == "ask" })
    }
}

/// Every Ask notice and status menu row has a notch rendition, or a reason it has none (add-ask D22).
@Suite @MainActor struct AskNotchParityTests {
    enum Rendition: Equatable {
        case island(String)
        case excluded(String)
    }

    /// Ask's floating bar notices.
    static let barNotices: [FloatingBarNotice] = [.answerReady(title: "Release plan")]

    /// Ask's status menu rows, by the title they start with.
    static let menuRows = ["Ask Halo…", "Continue: ", "Writing in "]

    static func rendition(_ notice: FloatingBarNotice) -> Rendition? {
        switch notice {
        case .answerReady: .island("IslandFault.askReady")
        default: nil
        }
    }

    static func rendition(menuRow row: String) -> Rendition? {
        switch row {
        case "Ask Halo…": .island("dial control ask")
        case "Writing in ": .island("AskWorkingRing")
        case "Continue: ": .excluded("Quick Ask's own reopen; the island has no chat history surface")
        default: nil
        }
    }

    @Test func everyAskNoticeHasAnIslandRendition() {
        for notice in Self.barNotices {
            #expect(Self.rendition(notice) != nil, "no island rendition for \(notice)")
        }
        #expect(Self.rendition(.answerReady(title: "x")) == .island("IslandFault.askReady"))
    }

    @Test func everyAskMenuRowHasARenditionOrAReason() {
        for row in Self.menuRows {
            #expect(Self.rendition(menuRow: row) != nil, "no island rendition or exclusion for \(row)")
        }
        #expect(StatusItemController.Menu.askRunningTitle(["a": .waitingForModel])?.hasPrefix("1 chat") == true)
        #expect(
            StatusItemController.Menu.askRunningTitle(["a": .writing(since: .now)])?.hasPrefix("Writing in ") == true)
    }
}
