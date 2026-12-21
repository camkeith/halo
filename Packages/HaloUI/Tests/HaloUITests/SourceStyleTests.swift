import AppKit
import HaloNotes
import Testing

@testable import HaloUI

/// Styled source mode's roles (design D5): links in ink with an underline (dotted when
/// unresolved), syntax in ink3, the heading ramp, and tokens drawn without accent or gold.
@Suite @MainActor struct SourceStyleTests {
    private func styled(_ text: String, resolver: SourceLinkResolver? = nil) throws -> HaloTextView {
        let harness = EditorHarness(text: text)
        let style = ReadingStyle(defaults: try #require(UserDefaults(suiteName: "SourceStyleTests")))
        harness.textView.sourceStyler = SourceStyler(readingStyle: style, resolver: resolver)
        return harness.textView
    }

    private func offset(of needle: String, in view: HaloTextView) -> Int {
        (view.string as NSString).range(of: needle).location
    }

    private func attribute(_ key: NSAttributedString.Key, _ needle: String, _ view: HaloTextView) -> Any? {
        view.textStorage?.attribute(key, at: offset(of: needle, in: view), effectiveRange: nil)
    }

    private func color(_ needle: String, _ view: HaloTextView, dark: Bool = false) -> UInt32? {
        srgb(attribute(.foregroundColor, needle, view) as? NSColor, dark: dark)
    }

    @Test func resolvedLinkIsInkWithSolidUnderline() throws {
        let view = try styled("See [[Q1 plan]] and [the site](https://example.com) now.", resolver: { _ in true })
        #expect(attribute(.underlineStyle, "Q1 plan", view) as? Int == NSUnderlineStyle.single.rawValue)
        for dark in [false, true] {
            let ink = dark ? HaloTokens.Color.ink.dark : HaloTokens.Color.ink.light
            #expect(color("Q1 plan", view, dark: dark) == ink)
            for accent in [HaloTokens.Color.graphite, HaloTokens.Color.goldInk, HaloTokens.Color.info] {
                #expect(color("Q1 plan", view, dark: dark) != (dark ? accent.dark : accent.light))
            }
        }
        #expect(color("[[", view) == HaloTokens.Color.ink3.light)
        #expect(color("]]", view) == HaloTokens.Color.ink3.light)
        #expect(attribute(.underlineStyle, "[[", view) == nil)
        #expect(attribute(.underlineStyle, "the site", view) as? Int == NSUnderlineStyle.single.rawValue)
        #expect(color("https", view) == HaloTokens.Color.ink3.light)
        #expect(attribute(.underlineStyle, "https", view) == nil)
    }

    @Test func missingHeadingGetsDottedUnderline() throws {
        var asked: [Link] = []
        let view = try styled("Read [[Q1 plan#Hiring]] and [[Q1 plan]].") { link in
            asked.append(link)
            if case .heading("Hiring") = link.anchor { return false }
            return true
        }
        let dotted = NSUnderlineStyle([.single, .patternDot]).rawValue
        let missing = offset(of: "Q1 plan#Hiring", in: view)
        #expect(view.textStorage?.attribute(.underlineStyle, at: missing, effectiveRange: nil) as? Int == dotted)
        let resolved = (view.string as NSString).range(of: "[[Q1 plan]]").location + 2
        #expect(
            view.textStorage?.attribute(.underlineStyle, at: resolved, effectiveRange: nil) as? Int
                == NSUnderlineStyle.single.rawValue)
        #expect(color("Q1 plan#Hiring", view) == HaloTokens.Color.ink.light)
        #expect(asked.map(\.target) == ["Q1 plan", "Q1 plan"])
    }

    @Test func unresolvedLinkWithDisplayUnderlinesTheDisplay() throws {
        let view = try styled("A [[Nowhere|the plan]] link.") { _ in false }
        let dotted = NSUnderlineStyle([.single, .patternDot]).rawValue
        #expect(attribute(.underlineStyle, "the plan", view) as? Int == dotted)
        #expect(color("Nowhere", view) == HaloTokens.Color.ink3.light)
        #expect(attribute(.underlineStyle, "Nowhere", view) == nil)
    }

    @Test func headingRamp() throws {
        let view = try styled("# One\n\n## Two\n\n### Three\n\n#### Four\n\n##### Five\n\n###### Six\n\nBody")
        let expected: [(String, CGFloat)] = [
            ("One", 20), ("Two", 17), ("Three", 15), ("Four", 15), ("Five", 15), ("Six", 15), ("Body", 14),
        ]
        for (word, size) in expected {
            let font = try #require(attribute(.font, word, view) as? NSFont)
            #expect(font.pointSize == size, "\(word)")
        }
        let h1 = try #require(attribute(.font, "One", view) as? NSFont)
        let weight =
            (h1.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
        #expect((weight ?? 0) >= NSFont.Weight.semibold.rawValue - 0.01)
        let paragraph = try #require(attribute(.paragraphStyle, "One", view) as? NSParagraphStyle)
        #expect(paragraph.minimumLineHeight == 24)
        #expect(paragraph.paragraphSpacingBefore > 0)
        #expect(color("# ", view) == HaloTokens.Color.ink3.light)
    }

    @Test func tokensAndBlocks() throws {
        let text = """
            A #project/alpha tag, `code`, ==marked==, **bold** and _soft_ ^abc123

            ```swift
            let x = 1
            ```

            > quoted line
            """
        let view = try styled(text)
        #expect(color("#project", view) == HaloTokens.Color.ink2.light)
        #expect(attribute(.haloInlineFill, "#project", view) as? String == "token")
        #expect(attribute(.haloInlineFill, "code`", view) as? String == "token")
        #expect(attribute(.haloInlineFill, "marked", view) as? String == "highlight")
        #expect(color("==marked", view) == HaloTokens.Color.ink3.light)
        let bold = try #require(attribute(.font, "bold", view) as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))
        let soft = try #require(attribute(.font, "soft", view) as? NSFont)
        #expect(soft.fontDescriptor.symbolicTraits.contains(.italic))
        #expect(color("^abc123", view) == HaloTokens.Color.ink3.light)
        #expect(attribute(.haloBlockDecoration, "```swift", view) as? String == "top")
        #expect(attribute(.haloBlockDecoration, "let x", view) as? String == "middle")
        let closing = (view.string as NSString).range(of: "```", options: .backwards).location
        #expect(
            view.textStorage?.attribute(.haloBlockDecoration, at: closing, effectiveRange: nil) as? String == "bottom")
        #expect(attribute(.haloBlockDecoration, "quoted", view) as? String == "single")
        let mono = try #require(attribute(.font, "let x", view) as? NSFont)
        #expect(mono.fontName.contains("Martian"))
    }

    @Test func noGoldOrGraphiteAnywhere() async throws {
        let view = try styled(try NoteFixtures.text("obsidian-features.md"), resolver: { _ in false })
        await view.sourceStyler?.waitUntilIdle()
        let storage = try #require(view.textStorage)
        let forbidden = [
            HaloTokens.Color.goldInk, HaloTokens.Color.markLight, HaloTokens.Color.markShadow,
            HaloTokens.Color.graphite,
        ].flatMap { [$0.light, $0.dark] }
        storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            for dark in [false, true] {
                #expect(!forbidden.contains(srgb(value as? NSColor, dark: dark) ?? 0))
            }
        }
    }

    /// Source draws `[[Roadmap\|the plan]]` in a table row as a link to "Roadmap" (task 1.14).
    @Test func escapedPipeLinkInATableRowIsALink() throws {
        var asked: [Link] = []
        let view = try styled("| Name | Link |\n| --- | --- |\n| Plan | [[Roadmap\\|the plan]] |") { link in
            asked.append(link)
            return true
        }
        #expect(asked.map(\.target) == ["Roadmap"])
        #expect(attribute(.underlineStyle, "the plan", view) as? Int == NSUnderlineStyle.single.rawValue)
    }
}
