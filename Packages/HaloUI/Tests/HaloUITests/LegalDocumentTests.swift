import Foundation
import HaloUI
import Testing

@Suite struct LegalDocumentTests {
    private let sample = """
        # Privacy Policy
        Effective date: 2026-12-04

        Halo stays on your Mac. See [What leaves your Mac](privacy.md#what-leaves-your-mac) and the [Terms](terms.md).

        ## What leaves your Mac

        - **Model downloads.** Halo downloads models from [Hugging Face](https://huggingface.co).
        - Nothing else leaves.

        """

    @Test func parsesHeadingsListsBoldAndBothKindsOfLink() {
        let document = LegalDocument.parse(sample)
        #expect(document.title == "Privacy Policy")
        #expect(document.blocks.contains { if case .heading(2) = $0.kind { return true } else { return false } })
        let bullets = document.blocks.filter { if case .bullet = $0.kind { return true } else { return false } }
        #expect(bullets.count == 2)
        let strong = bullets[0].inlines.contains { if case .strong = $0.style { return true } else { return false } }
        #expect(strong)
        let links = document.blocks.flatMap(\.inlines).compactMap { inline -> LegalDocument.Link? in
            if case .link(let link) = inline.style { return link }
            return nil
        }
        #expect(links.contains { if case .document("privacy") = $0.target { return true } else { return false } })
        #expect(links.contains { if case .document("terms") = $0.target { return true } else { return false } })
        #expect(links.contains { $0.opensInBrowser })
        #expect(
            !links.contains {
                if case .document("privacy") = $0.target { return $0.opensInBrowser } else { return false }
            })
    }

    @Test func bundledPolicyAndTermsParse() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for name in ["privacy", "terms"] {
            let text = try String(contentsOf: root.appending(path: "docs/legal/\(name).md"), encoding: .utf8)
            let document = LegalDocument.parse(text)
            #expect(!document.title.isEmpty)
            let links = document.blocks.flatMap(\.inlines).compactMap { inline -> LegalDocument.Link? in
                if case .link(let link) = inline.style { return link }
                return nil
            }
            #expect(links.contains { $0.opensInBrowser })
            #expect(
                links.contains { if case .document = $0.target { return !$0.opensInBrowser } else { return false } })
        }
    }

    @Test func bundledPolicyDescribesThisBuild() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let privacy = try String(contentsOf: root.appending(path: "docs/legal/privacy.md"), encoding: .utf8)
        let terms = try String(contentsOf: root.appending(path: "docs/legal/terms.md"), encoding: .utf8)
        let bundledPrivacy = try String(
            contentsOf: root.appending(path: "App/Resources/Legal/privacy.md"), encoding: .utf8)
        let bundledTerms = try String(contentsOf: root.appending(path: "App/Resources/Legal/terms.md"), encoding: .utf8)
        #expect(privacy == bundledPrivacy)
        #expect(terms == bundledTerms)
        for text in [privacy, terms] {
            #expect(text.contains("UserDefaults"))
            #expect(text.contains("last transcript"))
            #expect(text.contains("in memory"))
            #expect(text.contains("encrypted library"))
            #expect(text.contains("Dictation text is not written into that library."))
            #expect(text.contains("no recovery-key screen"))
            #expect(text.contains("no Offline switch"))
            #expect(!text.contains("no encrypted library"))
            #expect(!text.contains("no recovery key"))
            #expect(!text.contains("switch blocks"))
            #expect(!text.contains("keep your recovery key"))
            #expect(!text.contains("only your recovery key"))
        }
    }

    @MainActor @Test func browserLineNamesTheArrow() {
        #expect(LegalDocumentView.browserLine.contains("arrow"))
        #expect(LegalDocumentView.browserLine.contains("browser"))
    }
}
