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
        // add-trash-everywhere D12: Trash, Put Back and the ways to erase sooner are described, and Trash is no
        // longer listed as missing from this build.
        for words in ["Put Back", "Delete Immediately", "Delete Now", "Empty Trash", "Erase Immediately", "30 days"] {
            #expect(privacy.contains(words), "\(words)")
        }
        #expect(!privacy.contains("**Delete now**, Trash"))
        #expect(terms.contains("waits in the Trash for 30 days"))
        for text in [privacy, terms] {
            #expect(text.contains("UserDefaults"))
            #expect(text.contains("last transcript"))
            #expect(text.contains("in memory"))
            #expect(text.contains("encrypted library"))
            #expect(text.contains("keeps your dictations and their audio in an encrypted library on your Mac"))
            #expect(text.contains("30 days unless you change it"))
            #expect(text.contains("dictation history"))
            #expect(text.contains("no recovery-key screen"))
            #expect(text.contains("Offline in Settings › Privacy pauses managed model downloads"))
            #expect(!text.contains("not written into that library"))
            #expect(!text.contains("does not keep the dictation audio"))
            #expect(!text.contains("does not keep that audio"))
            #expect(!text.contains("secure erase"))
            #expect(!text.contains("no encrypted library"))
            #expect(!text.contains("no recovery key"))
            #expect(!text.contains("switch blocks"))
            #expect(!text.contains("keep your recovery key"))
            #expect(!text.contains("only your recovery key"))
        }
        // The privacy policy describes the journal, recovery that never types, the two windows and deletion
        // (add-dictation-history D2, D4, D5; gap-local-data-protection 9.6).
        #expect(privacy.contains("while you speak"))
        #expect(privacy.contains("Halo never types recovered words into an app."))
        #expect(privacy.contains("**Keep dictations** is 30 days"))
        #expect(privacy.contains("**Keep dictation audio** is Same as dictations"))
        #expect(privacy.contains("**Delete All Dictations**"))
        #expect(privacy.contains("removes its words from the search index"))
        #expect(privacy.contains("local snapshots of your disk for up to 24 hours"))
        // Notes, attachments, Today, remote images, history and text services (add-notes-editor D21).
        #expect(privacy.contains("a Mac app for dictation, for notes,"))
        #expect(privacy.contains("**Today's note.**"))
        #expect(privacy.contains("whatever Keep dictations says"))
        #expect(privacy.contains("only when you click Load or Load All"))
        #expect(privacy.contains("**Remove from history**, in a note's History"))
        #expect(privacy.contains("Allow Writing Tools, Look Up, Translate and Services in Halo's text"))
        #expect(!privacy.contains("Halo has no switch that sends its text to Apple"))
        #expect(!privacy.contains("it is not written into a note"))
        #expect(!privacy.contains("**Version history** would"))
        #expect(!privacy.contains("This build does not keep a dictation history."))
        #expect(!privacy.contains("**Dictation history** would be kept"))
        #expect(!privacy.contains("**Dictation audio** would be kept"))
        #expect(terms.contains("[Keeping and deleting data](privacy.md#keeping-and-deleting-data)"))
    }

    @Test func legalScopeRequirementDescribesTheCurrentBuild() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let delta = root.appending(path: "openspec/changes/add-license/specs/legal-pages/spec.md")
        let archived = root.appending(path: "openspec/specs/legal-pages/spec.md")
        let specURL = FileManager.default.fileExists(atPath: delta.path) ? delta : archived
        let spec = try String(contentsOf: specURL, encoding: .utf8)
        let heading = try #require(spec.range(of: "### Requirement: Publisher, contact and no placeholders\n"))
        let requirement = try #require(spec[heading.upperBound...].split(separator: "\n").first)
        #expect(requirement.contains("the current build of Halo and the website"))
        #expect(!requirement.contains("not yet available"))

        for name in ["privacy", "terms"] {
            let text = try String(contentsOf: root.appending(path: "docs/legal/\(name).md"), encoding: .utf8)
            let opening = try #require(text.components(separatedBy: "\n\n").dropFirst().first)
            #expect(opening.contains("this build of Halo"), "\(name) opening")
            #expect(opening.contains("this website"), "\(name) opening")
            #expect(!opening.contains("not yet available"), "\(name) opening")
        }
    }

    @MainActor @Test func browserLineNamesTheArrow() {
        #expect(LegalDocumentView.browserLine.contains("arrow"))
        #expect(LegalDocumentView.browserLine.contains("browser"))
    }
}
