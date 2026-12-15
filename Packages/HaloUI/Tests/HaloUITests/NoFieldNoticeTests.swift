import Testing

@testable import HaloUI

/// The no-field toast names where the words went (add-notes-editor D17): Dictations alone is D2, nowhere is D3, and
/// today's note, alone or with Dictations, says so with Open Today.
struct NoFieldNoticeTests {
    static let cases: [(NoFieldDestinations, String, String?, HaloNotice.Action.Effect?)] = [
        ([.dictations, .today], "Saved to Dictations and Today.", "Open Today", .openToday),
        (.today, "Saved to Today.", "Open Today", .openToday),
        (.dictations, "Saved to Dictations.", "Open in Dictations", .openLastDictation),
        ([], "Copied. Press \u{2318}V to paste.", nil, nil),
    ]

    @Test(arguments: cases)
    func eachDestinationHasItsSentence(
        savedTo: NoFieldDestinations, detail: String, verb: String?, effect: HaloNotice.Action.Effect?
    ) {
        let notice = NoticeCatalog.noField(savedTo: savedTo)
        #expect(notice.title == "No text field.")
        #expect(notice.detail == detail)
        #expect(notice.action?.verb == verb)
        #expect(notice.action?.effect == effect)
        #expect(notice.role == .info)
        #expect(notice.key == "outcome")
        #expect(!(notice.title + (notice.detail ?? "")).contains("\u{2014}"))
    }

    @Test func dictationsAloneAndNowhereAreTheCatalogRows() {
        #expect(NoticeCatalog.noField(savedTo: .dictations) == NoticeCatalog.d2())
        #expect(NoticeCatalog.noField(savedTo: []) == NoticeCatalog.d3())
    }

    @Test func theBarShowsTheSentenceAsItsLabel() {
        let notice = NoticeCatalog.noField(savedTo: [.dictations, .today])
        let model = FloatingBarModel(kind: .notice(notice))
        #expect(model.accessibilityLabel == "No text field. Saved to Dictations and Today.")
    }
}
