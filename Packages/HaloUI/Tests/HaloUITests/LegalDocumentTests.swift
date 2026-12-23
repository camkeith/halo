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

    @Test func sectionLinksKeepTheirAnchorAndHeadingsGetGitHubAnchors() {
        let document = LegalDocument.parse(sample)
        let links = document.blocks.flatMap(\.inlines).compactMap { inline -> LegalDocument.Link? in
            if case .link(let link) = inline.style { return link }
            return nil
        }
        #expect(links.contains { $0.target == .document("privacy") && $0.anchor == "what-leaves-your-mac" })
        #expect(links.contains { $0.target == .document("terms") && $0.anchor == nil })
        #expect(document.blocks.contains { $0.anchor == "what-leaves-your-mac" })
        #expect(
            LegalDocument.anchor(for: "Third-party models, components and services")
                == "third-party-models-components-and-services")
        #expect(
            LegalDocument.anchor(for: "Ask, Halo's agent, and connected tools") == "ask-halos-agent-and-connected-tools"
        )
        let repeated = LegalDocument.parse("# T\n\n## Contact\n\n## Contact\n")
        #expect(repeated.blocks.compactMap(\.anchor) == ["t", "contact", "contact-1"])
    }

    /// Every `privacy.md#x` and `terms.md#x` link in both bundled documents names a heading in that document, so a
    /// section link inside Halo always lands somewhere (update-legal-terms, audit round 6, finding 6).
    @Test func everyBundledSectionLinkResolvesToAHeading() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var documents: [String: LegalDocument] = [:]
        for name in ["privacy", "terms"] {
            let text = try String(contentsOf: root.appending(path: "App/Resources/Legal/\(name).md"), encoding: .utf8)
            documents[name] = LegalDocument.parse(text)
        }
        var checked = 0
        for (name, document) in documents {
            for inline in document.blocks.flatMap(\.inlines) {
                guard case .link(let link) = inline.style, case .document(let target) = link.target,
                    let anchor = link.anchor
                else { continue }
                checked += 1
                let anchors = Set(documents[target]?.blocks.compactMap(\.anchor) ?? [])
                #expect(anchors.contains(anchor), "\(name).md links to \(target).md#\(anchor)")
            }
        }
        #expect(checked > 20)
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
        #expect(terms.contains("A deleted dictation, meeting, note or chat waits in Trash"))
        // Storage details live in the Privacy Policy; the Terms say it in plain words and point there
        // (update-legal-terms, audit round 2, finding 17).
        #expect(privacy.contains("UserDefaults"))
        #expect(privacy.contains("last transcript"))
        #expect(privacy.contains("in memory"))
        #expect(privacy.contains("keeps your dictations and their audio in an encrypted library on your Mac"))
        #expect(privacy.contains("30 days unless you change it"))
        #expect(privacy.contains("dictation history"))
        let termsStorage =
            "keeps your dictations, and their audio (by default for a shorter time), in an encrypted library"
        #expect(terms.contains(termsStorage))
        #expect(terms.contains("[Privacy Policy](privacy.md)"))
        for text in [privacy, terms] {
            #expect(text.contains("encrypted library"))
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
            // Settings › Privacy verifies the recovery key, and Settings has no Always-on pane (update-legal-terms 7.6).
            #expect(!text.contains("no recovery-key screen"))
            #expect(!text.contains("Always-on pane"))
        }
        #expect(privacy.contains("You can verify your recovery key in Settings › Privacy."))
        #expect(privacy.contains("before the next time you save a note or import files"))
        #expect(terms.contains("Save your verified recovery key separately from the encrypted backup."))
        // The privacy policy describes the journal, recovery that never types, the two windows and deletion
        // (add-dictation-history D2, D4, D5; gap-local-data-protection 9.6).
        #expect(privacy.contains("while you speak"))
        #expect(privacy.contains("Halo never types recovered words into an app."))
        #expect(privacy.contains("**Keep dictations** is 30 days"))
        #expect(privacy.contains("**Keep dictation audio** is 7 days"))
        #expect(privacy.contains("**Delete All Dictations**"))
        #expect(privacy.contains("removes its words from the search index"))
        #expect(privacy.contains("local snapshots of your disk for up to 24 hours"))
        // Notes, attachments, Today, remote images, history and text services (add-notes-editor D21).
        #expect(privacy.contains("a Mac app for dictation, for recording meetings, for notes,"))
        #expect(privacy.contains("**Today's note.**"))
        #expect(privacy.contains("whatever Keep dictations says"))
        #expect(privacy.contains("Only when you click Load, or Load All"))
        #expect(privacy.contains("**Remove from history**, in a note's History"))
        #expect(privacy.contains("Allow Writing Tools, Look Up, Translate and Services in Halo's text"))
        #expect(!privacy.contains("Halo has no switch that sends its text to Apple"))
        #expect(!privacy.contains("it is not written into a note"))
        #expect(!privacy.contains("**Version history** would"))
        #expect(!privacy.contains("This build does not keep a dictation history."))
        // No absolute promise that a crash cannot lose a dictation (audit round 6, finding 1).
        #expect(!privacy.contains("cannot lose"))
        #expect(!privacy.contains("**Dictation history** would be kept"))
        #expect(!privacy.contains("**Dictation audio** would be kept"))
        #expect(terms.contains("[Keeping and deleting data](privacy.md#keeping-and-deleting-data)"))
        #expect(privacy.contains("Erasing a dictation deletes its record"))
        #expect(!privacy.contains("**Trash for dictations** is designed"))
        #expect(privacy.contains("**Restore** puts the whole meeting back"))
        #expect(terms.contains("A deleted dictation, meeting, note or chat waits in Trash for up to 30 days"))
        // add-notes-editor: Offline also stops remote images in notes.
        #expect(privacy.contains("stops remote images in notes from loading"))
        // What 0.1.0 added: marks on Ask messages, speaker names, word times (update-legal-terms 7.6).
        #expect(privacy.contains("which parts of it you typed, which you dictated, with the dictation they came from"))
        #expect(privacy.contains("the names you type for them, with the earlier names"))
        // A dictation's words are timed once its detail is open, without Play (add-transcript-player D6); a meeting's
        // when it plays, when the pointer enters its player, or on a click on a word, also while nothing plays. The
        // times are never stored.
        #expect(
            privacy.contains(
                "**When each word of a dictation or a meeting was said:** worked out when you open the dictation, or when"
                    + " you play the meeting, point at its player or click a word in its transcript, kept in memory"
                    + " only, and never saved."))
        #expect(
            privacy.contains("working out when each word of a dictation was said, once you open it in Dictations."))
        #expect(
            privacy.contains(
                "working out when each word was said when you play a meeting back, point at its player or click a word in"
                    + " its transcript,"))
        // Two retention promises: the marks go with their message, and a voice command lives as long as its panel.
        #expect(privacy.contains("those marks are kept with that message and deleted with it."))
        #expect(
            privacy.contains(
                "- **A voice command, the text it read and its result:** in memory until you close its panel."))
        #expect(privacy.contains("does not save the command, its audio or a result you discard."))
        // What Ask keeps to start the next reply sooner has its own line in the list (speed-up-answers 2.8).
        #expect(
            privacy.contains(
                "- **What Ask has just read, kept to start the next reply sooner:** in memory, for up to five minutes"
                    + " after Halo finishes with the last question it began to read."))
        // Memory is off in this build, so the Planned section names it.
        #expect(
            privacy.contains(
                "- what you tell Halo to remember, as short sentences with their sources and dates, which you could"
                    + " see, correct and forget;"))
        #expect(privacy.contains("for asking questions about your library"))
        #expect(terms.contains("a memory of what you tell Halo to remember, and an agent that acts for you are not in"))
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
