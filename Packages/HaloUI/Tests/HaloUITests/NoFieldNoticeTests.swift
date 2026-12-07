import Testing

@testable import HaloUI

/// The no-field notice names where the words went (add-notes-editor D17), on the floating bar and the island, with
/// Open only when they were saved somewhere.
struct NoFieldNoticeTests {
    static let cases: [(NoFieldDestinations, String, String?)] = [
        ([.dictations, .today], "No text field. Saved to Dictations and Today.", "Open"),
        (.today, "No text field. Saved to Today.", "Open"),
        (.dictations, "No text field. Saved to Dictations.", "Open"),
        ([], "No text field. Copied instead.", nil),
    ]

    @Test(arguments: cases)
    func eachDestinationHasItsSentence(savedTo: NoFieldDestinations, message: String, action: String?) {
        let notice = FloatingBarNotice.noTextField(savedTo: savedTo)
        #expect(notice.message == message)
        #expect(notice.actionTitle == action)
        #expect(notice.detail == nil)
        #expect(notice.status == .info)
        #expect(!notice.message.contains("\u{2014}"))
        let island = NoticeKind.noFieldNotice(savedTo: savedTo)
        #expect(island.title == message)
        #expect(island.action == (action ?? "Paste"))
    }

    @Test func theBarShowsTheSentenceAsItsLabel() {
        let notice = FloatingBarNotice.noTextField(savedTo: [.dictations, .today])
        let model = FloatingBarModel(kind: .notice(notice))
        #expect(model.kind == .notice(notice))
        #expect(model.accessibilityLabel == "No text field. Saved to Dictations and Today.")
    }
}
