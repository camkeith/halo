import SwiftUI

/// One wrapping sentence with the Terms and Privacy Policy as in-app links. Ink and an underline, never gold.
enum LegalAssentText {
    static func attributed(_ sentence: String) -> AttributedString {
        var text = AttributedString(sentence)
        link(&text, title: "Terms of Service", url: "halo-legal://terms")
        link(&text, title: "Privacy Policy", url: "halo-legal://privacy")
        return text
    }

    @MainActor static func handle(
        _ url: URL, openTerms: @MainActor () -> Void, openPrivacy: @MainActor () -> Void
    ) {
        switch url.host {
        case "terms": openTerms()
        case "privacy": openPrivacy()
        default: break
        }
    }

    private static func link(_ text: inout AttributedString, title: String, url: String) {
        guard let range = text.range(of: title), let link = URL(string: url) else { return }
        text[range].link = link
        text[range].underlineStyle = .single
    }
}
