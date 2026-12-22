import Foundation
import HaloCore
import HaloUI
import Testing

/// The Writing style section's strings and rows, word for word from add-writing-styles-and-languages D6.
@Suite struct WritingStyleStateTests {
    private typealias S = WritingStyleRowsState

    private static let messages = S.App(
        id: "com.apple.MobileSMS", name: "Messages", iconKey: "/System/Applications/Messages.app")
    private static let whatsApp = S.App(
        id: "net.whatsapp.WhatsApp", name: "WhatsApp", iconKey: "/Applications/WhatsApp.app")
    private static let xcode = S.App(
        id: "com.apple.dt.Xcode", name: "Xcode", iconKey: "/Applications/Xcode.app", keepsWording: true)

    @Test func everyFixedString() {
        #expect(S.title == "Writing style")
        #expect(
            S.footnote
                == "Halo writes to fit where you are. Your words stay the same; the style sets punctuation and "
                + "capitals.")
        #expect(S.editTitle == "Edit…")
        #expect(S.doneTitle == "Done")
        #expect(S.styleTitle == "Style")
        #expect(S.finalPeriodTitle == "Final period")
        #expect(S.lowercaseTitle == "Start sentences in lowercase")
        #expect(S.addAppTitle == "Add App…")
        #expect(S.restoreDefaultsTitle == "Restore Defaults")
        #expect(S.keepsWordingCaption == "Keeps your wording")
        #expect(
            S.repairFootnote
                == "Two dictations in one message are joined with a period when Match the text around the cursor is "
                + "on.")
        #expect(S.sectionID == "cleanup.styles")
    }

    @Test func theFinalPeriodOptionsReadAsPlanned() {
        #expect(
            FinalPeriod.allCases.map(\.title) == [
                "Keep it", "Leave it out of one-sentence messages", "Leave it out",
            ])
    }

    @Test func thereIsOneRowPerKindInReadingOrder() {
        let state = S()
        #expect(state.rows.map(\.kind) == [.email, .workChat, .personal, .other])
        #expect(state.rows.map(\.title) == ["Email", "Work chat", "Personal messages", "Everywhere else"])
        #expect(
            state.rows.map(\.summary) == [
                "Standard", "Standard, no period on one-liners", "Casual, no final period", "Standard",
            ])
    }

    @Test func aRowListsItsApps() {
        let row = S.Row.defaults(for: .personal, apps: [Self.messages, Self.whatsApp])
        #expect(row.appsLine == "Messages, WhatsApp")
        #expect(S.Row.defaults(for: .personal).appsLine == "No apps yet")
        #expect(S.Row.defaults(for: .other).appsLine == nil)
    }

    @Test func veryCasualSetsTheOtherTwoRows() {
        var row = S.Row.defaults(for: .personal)
        #expect(!row.forcesFields)
        row.preset = .veryCasual
        #expect(row.forcesFields)
    }

    @Test func anAppThatKeepsItsWordingSaysSo() {
        let row = S.Row.defaults(for: .workChat, apps: [Self.xcode])
        #expect(row.apps.first?.keepsWording == true)
        #expect(row.apps.first?.removeLabel == "Remove Xcode")
    }

    @Test func theRowsDimWithCleanupOff() {
        #expect(S().enabled)
        #expect(!S(enabled: false).enabled)
    }

    @Test func aRowIsFoundByItsKind() {
        let state = S()
        #expect(state.row(.workChat)?.kind == .workChat)
        #expect(state.row(.email)?.finalPeriod == .keep)
        #expect(S(rows: []).row(.email) == nil)
    }

    @Test func theStyleRadioMatchesTheCleanupStyles() {
        // The sheet reuses the Cleanup section's three titles, so they cannot drift apart.
        #expect(CleanupRowsState.Style.allCases.map(\.rawValue) == CleanupStyle.allCases.map(\.rawValue))
    }

    @Test func aLearnedHabitCarriesItsLine() {
        let row = S.Row(kind: .workChat, learned: [S.Learned(trait: .finalPeriod, count: 4, of: 5)])
        #expect(row.learnedLine == "Learned from your edits")
        #expect(row.learned(.finalPeriod)?.line == "Learned from 4 of the last 5 dictations Halo could check")
        #expect(row.learned(.lowercase) == nil)
        #expect(S.Row(kind: .workChat).learnedLine == nil)
    }

    /// Restore Defaults forgets the signs behind a habit, so one sign is enough to offer it.
    @Test func restoreDefaultsIsOfferedForAChoiceOrASign() {
        #expect(!S.Row.defaults(for: .workChat).canRestore)
        #expect(S.Row(kind: .workChat, isCustomized: true).canRestore)
        #expect(S.Row(kind: .workChat, hasSigns: true).canRestore)
    }

    @Test func theLanguageLineSaysWhatAStyleDoes() {
        let english = S.Language(name: "English", reach: StyleReach(.en))
        let german = S.Language(name: "German", reach: StyleReach(.de))
        let spanish = S.Language(name: "Spanish", reach: StyleReach(.es))
        let polish = S.Language(name: "Polish", reach: StyleReach(.pl))
        let japanese = S.Language(name: "Japanese", reach: StyleReach(.ja))
        #expect(S().languageLine == nil)
        #expect(S(languages: [english]).languageLine == nil)
        #expect(
            S(languages: [english, german]).languageLine
                == "In German, a style changes only the final period and capitals. Casual phrasing and email layout "
                + "are English only.")
        #expect(
            S(languages: [german, spanish, polish]).languageLine?.hasPrefix("In German, Spanish and Polish, a style")
                == true)
        #expect(S(languages: [english, japanese]).languageLine == "Styles change nothing in Japanese.")
        #expect(
            S(languages: [spanish, japanese]).languageLine?.hasSuffix("Styles change nothing in Japanese.") == true)
    }
}
