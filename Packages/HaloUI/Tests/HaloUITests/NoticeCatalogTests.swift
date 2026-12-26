import AppKit
import HaloUI
import Testing

/// Every row of the notice catalog, built with long fixture names (improve-notch-island D16, task 5.2).
enum NoticeFixtures {
    static let app = "Microsoft Word"
    static let device = "MacBook Pro Microphone"
    static let model = "Parakeet Ultra"
    static let failure = "Couldn't reach huggingface.co."
    static let chord = "\u{2303}\u{21E7}\u{2318}N"

    /// One notice per catalog row, in `HaloNotice.Row.allCases` order, plus the forms a row can take.
    static func everyNotice(app: String = app, device: String = device) -> [HaloNotice] {
        [
            NoticeCatalog.b1(), NoticeCatalog.b2(device: device), NoticeCatalog.b4(modelName: model, percent: 62),
            NoticeCatalog.b4(modelName: model, percent: nil), NoticeCatalog.b5(),
            NoticeCatalog.d1(app: app), NoticeCatalog.d2(), NoticeCatalog.d3(), NoticeCatalog.d4(),
            NoticeCatalog.d5(app: app), NoticeCatalog.d6(), NoticeCatalog.d7(), NoticeCatalog.d8(),
            NoticeCatalog.d9(), NoticeCatalog.d10(), NoticeCatalog.d10(retried: true), NoticeCatalog.d11(),
            NoticeCatalog.d12(), NoticeCatalog.d13(app: app),
            NoticeCatalog.pasteboardRejected(), NoticeCatalog.quitting(), NoticeCatalog.c1(untilRelaunch: false),
            NoticeCatalog.c1(untilRelaunch: true), NoticeCatalog.t1(chord: chord),
            NoticeCatalog.h1(), NoticeCatalog.h2(), NoticeCatalog.h3(), NoticeCatalog.h4(), NoticeCatalog.h5(),
            NoticeCatalog.l1(count: 1), NoticeCatalog.l1(count: 3),
            NoticeCatalog.m3(modelID: "parakeet-ultra", modelName: model, failureSentence: failure),
            NoticeCatalog.m4(modelID: "parakeet-ultra", modelName: model, neededGB: 1.2, freeGB: 0.4),
            NoticeCatalog.m5(modelID: "parakeet-ultra", modelName: model),
            NoticeCatalog.m2(modelID: "parakeet-ultra", modelName: model),
            NoticeCatalog.m2(modelID: "qwen", modelName: model, downloadOnly: true), NoticeCatalog.m6(count: 2),
            NoticeCatalog.library(.dictationCleanupIncomplete), NoticeCatalog.library(.forgetRefused),
            NoticeCatalog.library(.forgetIncomplete), NoticeCatalog.library(.erasureIncomplete(.trash)),
            NoticeCatalog.c2(),
            NoticeCatalog.personal(id: UUID(), confirmation: true, actionable: true),
        ]
    }
}

@Suite struct NoticeCatalogTests {
    private let all = NoticeFixtures.everyNotice()

    @Test func everyRowHasAFactory() {
        #expect(Set(all.map(\.row)) == Set(HaloNotice.Row.allCases))
    }

    @Test func anUnfinishedErasureSaysWhatIsLeftInTheToast() {
        #expect(
            NoticeCatalog.library(.erasureIncomplete(.trash)).accessibilityDetail
                == "Some items may already be erased. Anything left is still in Trash. Halo will finish cleaning up.")
    }

    @Test func everySymbolExistsOnThisMac() {
        var symbols = Set(HaloNotice.Role.allCases.map(\.badgeSymbol))
        for notice in all {
            if case .symbol(let name) = notice.trailing { symbols.insert(name) }
            if let action = notice.action { symbols.insert(action.symbol) }
        }
        for name in symbols.sorted() {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "missing \(name)")
        }
    }

    @Test(arguments: [NoticeCatalog.LibraryOutcome.Revert.undo, .redo], [false, true])
    func stoppedLibraryRevertReportsTheReciprocalCommand(
        operation: NoticeCatalog.LibraryOutcome.Revert, hasInverse: Bool
    ) {
        let notice = NoticeCatalog.library(.revertUnavailable(operation, .failed, partial: hasInverse))
        let inverse = operation == .undo ? "Redo" : "Undo"
        let detail =
            hasInverse
            ? "\(inverse) is available for the steps Halo completed."
            : "This attempt added no \(inverse) command."
        #expect(notice.key == "library.\(operation.rawValue.lowercased())")
        #expect(notice.title == "\(operation.rawValue) stopped")
        #expect(notice.detail == detail)
        #expect(notice.announce.text == "\(operation.rawValue) stopped \(detail)")
        #expect(notice.action == nil)
        #expect(notice.home == .none)
    }

    @Test func passwordFieldNoticeNeverOffersPaste() {
        let d9 = NoticeCatalog.d9()
        #expect(d9.title == "Not typed into a password field, and not kept.")
        #expect(d9.announce.text == d9.title)
        #expect(d9.action == nil)
        #expect(!d9.title.localizedCaseInsensitiveContains("paste"))
        #expect(d9.detail == nil)
    }

    @Test func featureToastsKeepTheirOwnKeySpaceAndNeverTakeTheHotkeyTier() {
        let id = UUID()
        let notice = NoticeCatalog.feature(
            id: id, key: "meeting.stop.1", title: "Recording stopped", detail: "Your Mac went to sleep.",
            tier: .p0, role: .warning, actionVerb: "Resume", life: 12)
        #expect(notice.key == "feature.meeting.stop.1")
        #expect(notice.featureID == id)
        #expect(notice.tier == .p1)
        #expect(notice.action?.verb == "Resume")
        #expect(notice.action?.effect == .feature)
        #expect(notice.action?.activates == HaloNotice.Action.Activation.none)
        #expect(notice.life == 12)
        #expect(notice.home == .none)
        #expect(notice.announce.text == "Recording stopped Your Mac went to sleep.")

        let quiet = NoticeCatalog.feature(id: id, key: "ask.answer", title: "Answer ready", detail: nil, tier: .p3)
        #expect(quiet.action == nil)
        #expect(quiet.life == NoticeCatalog.life(row: .operationResult, tier: .p3, hasAction: false))
        #expect(quiet.announce.priority == .medium)
    }

    /// A feature can say its own sentence to VoiceOver (the call offer names the chord that records,
    /// add-notch-meetings D10); an empty one keeps the title and detail, and the priority stays the tier's and role's.
    @Test func aFeaturesOwnSentenceReplacesTheSpokenTitle() {
        func notice(_ announcement: String?, role: HaloNotice.Role = .info) -> HaloNotice {
            NoticeCatalog.feature(
                id: UUID(), key: "meeting.offer", title: "Zoom is using your mic.", detail: nil, role: role,
                actionVerb: "Record", life: 20, announcement: announcement)
        }
        let spoken = "Zoom is using your mic. Record from the Halo menu or press Option-Command-R."
        #expect(notice(spoken).announce == .init(text: spoken, priority: .medium))
        #expect(notice(spoken).title == "Zoom is using your mic.")
        #expect(notice(spoken, role: .warning).announce.priority == .high)
        for none in [nil, ""] { #expect(notice(none).announce.text == "Zoom is using your mic.") }
    }

    @Test func livesFollowTheAction() {
        for notice in all {
            let expected: TimeInterval =
                switch (notice.row, notice.tier) {
                case (.c2, _): 1.5
                case (_, .p0): 8
                case (_, .p1): notice.action == nil ? 4 : 6
                case (_, .p2): 6
                case (_, .p3): 4
                }
            #expect(notice.life == expected, "\(notice.row)")
        }
        #expect(NoticeCatalog.d12().life == 6)
        #expect(NoticeCatalog.d2().life == 6)
        #expect(NoticeCatalog.c1(untilRelaunch: false).life == 6)
    }

    @Test func everyRowButTheConfirmationAndTheTipHasAHome() {
        for notice in all {
            if notice.row == .c2 || notice.row == .t1 || notice.row == .personal || notice.row == .operationResult {
                #expect(notice.home == .none, "\(notice.row)")
            } else {
                #expect(notice.home != .none, "\(notice.row)")
            }
        }
    }

    @Test func tiersMatchTheInventory() {
        let tiers: [HaloNotice.Tier: Set<HaloNotice.Row>] = [
            .p0: [.b1, .b2, .b4, .b5],
            .p1: [
                .d1, .d2, .d3, .d4, .d5, .d6, .d7, .d8, .d9, .d10, .d11, .d12, .d13,
                .pasteboardRejected, .quitting, .c1, .t1, .personal, .operationResult,
            ],
            .p2: [.h1, .h2, .h3, .h4, .h5, .l1, .m3, .m4, .m5],
            .p3: [.m2, .m6, .c2],
        ]
        for notice in all { #expect(tiers[notice.tier]?.contains(notice.row) == true, "\(notice.row)") }
    }

    @Test func theInventoryWordsForAnAppThatCannotBeTypedInto() {
        let d5 = NoticeCatalog.d5(app: "Figma")
        #expect(d5.title == "Halo can't type into Figma.")
        #expect(d5.detail == "Copied. Press ⌘V to paste.")
        #expect(d5.role == .warning)
        #expect(d5.trailing == .symbol("doc.on.clipboard"))
        if #available(macOS 27.3, *) {
            #expect(d5.action?.verb == "Choose an App…" && d5.action?.activates == .halo)
        } else {
            #expect(d5.action?.verb == "Open Privacy & Security" && d5.action?.activates == .systemSettings)
        }
    }

    @Test func nothingHeardOffersAMicrophone() {
        let d12 = NoticeCatalog.d12()
        #expect(d12.title == "Halo heard nothing.")
        #expect(d12.detail == "Check the microphone.")
        #expect(d12.action?.verb == "Choose a microphone")
        #expect(d12.home == .menuLine)
    }

    @Test func retryInPlaceThenOpenInDictations() {
        #expect(NoticeCatalog.d10().action?.effect == .retryTranscription)
        #expect(NoticeCatalog.d10().action?.activates == HaloNotice.Action.Activation.none)
        #expect(NoticeCatalog.d10(retried: true).action?.effect == .openLastDictation)
        #expect(NoticeCatalog.d13(app: "Mail").action?.verb == "Paste into Mail")
    }

    @Test func figuresAndCoalescing() {
        #expect(NoticeCatalog.b4(modelName: "Parakeet Ultra", percent: 62).trailing == .figure("62%"))
        #expect(NoticeCatalog.b4(modelName: "Parakeet Ultra", percent: 62).detail == "Parakeet Ultra 62% downloaded.")
        #expect(NoticeCatalog.b4(modelName: "Parakeet Ultra", percent: nil).detail == "Not downloaded.")
        #expect(NoticeCatalog.l1(count: 3).title == "Recovered 3 dictations.")
        #expect(
            NoticeCatalog.m4(modelID: "x", modelName: "X", neededGB: 1.2, freeGB: 0.4).detail
                == "Needs 1.2 GB free. 0.4 GB is free.")
        let m3 = NoticeCatalog.m3(modelID: "x", modelName: "X", failureSentence: "Nope.")
        #expect(m3.key == NoticeCatalog.m2(modelID: "x", modelName: "X").key)
    }

    @Test func badgesDifferByShape() {
        #expect(Set(HaloNotice.Role.allCases.map(\.badgeSymbol)).count == 3)
    }

    @Test func announcementsArePrioritisedByTierAndRole() {
        for notice in all {
            let high = notice.tier == .p0 || (notice.tier == .p1 && notice.role != .info)
            #expect(notice.announce.priority == (high ? .high : .medium), "\(notice.row)")
            let copy = [notice.accessibilityTitle, notice.accessibilityDetail].compactMap { $0 }.joined(separator: " ")
            #expect(notice.announce.text == copy)
        }
    }
}
