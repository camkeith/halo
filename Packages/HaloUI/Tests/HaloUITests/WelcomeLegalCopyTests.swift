import Foundation
import HaloUI
import Testing

@MainActor
struct WelcomeLegalCopyTests {
    @Test func welcomeLineNamesTheButtonsArbitrationAndTheOptOut() {
        let line = WelcomeLegalCopy.full
        #expect(line.contains("Get Started"))
        #expect(line.contains("Download Later"))
        #expect(line.contains("Terms of Service"))
        #expect(line.contains("binding individual arbitration"))
        #expect(line.contains("waiver of class actions and jury trials"))
        #expect(line.contains("opt out within 30 days"))
        #expect(line.contains("Privacy Policy"))
        #expect(!line.contains("By continuing"))
    }

    @Test func termsSheetNamesAgreeQuitAndTheSameWaiver() {
        #expect(TermsAssentSheet.agreeTitle == "Agree")
        #expect(TermsAssentSheet.quitTitle == "Quit")
        #expect(TermsAssentSheet.message.contains("binding individual arbitration"))
        #expect(TermsAssentSheet.message.contains("waiver of class actions and jury trials"))
        #expect(TermsAssentSheet.message.contains("30 days"))
        #expect(TermsAssentSheet.message.contains("Terms of Service"))
        #expect(TermsAssentSheet.message.contains("Privacy Policy"))
    }

    @Test func privacyPolicyStoresTheAcceptedTermsVersionAndDate() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sentence = "Halo also stores in preferences which version of these terms you agreed to and the date"
        let privacy = try String(contentsOf: root.appending(path: "docs/legal/privacy.md"), encoding: .utf8)
        let bundled = try String(contentsOf: root.appending(path: "App/Resources/Legal/privacy.md"), encoding: .utf8)
        #expect(privacy == bundled)
        #expect(privacy.contains(sentence))
        #expect(privacy.contains("so that it can tell when to ask you again"))
    }
}
