import AppKit
import CoreText
import HaloUI
import Testing

/// Every notice and meta row fits without truncation (improve-notch-island report 17 §5.2 rule, §3.3, D16;
/// task 5.4): titles at SF 13 Medium and details at SF 12 within the 400 pt notice's 308 pt column, the floating
/// bar card's 224 pt column on at most two lines, captions and meta rows at SF 11.
@Suite struct NoticeCopyFitTests {
    private static var titleFont: NSFont { NSFont.systemFont(ofSize: 13, weight: .medium) }
    private static var detailFont: NSFont { NSFont.systemFont(ofSize: 12) }
    private static var captionFont: NSFont { NSFont.systemFont(ofSize: 11) }

    /// The 400 pt cap less 92.
    private static let notchColumn: CGFloat = 308
    /// The 320 pt notice's column.
    private static let notchDefaultColumn: CGFloat = 228
    /// 320 − 2 × 12 − 28 − 8 − 28 − 8 (D16).
    private static let barColumn: CGFloat = 224
    /// The dial's content width.
    private static let metaColumn: CGFloat = 296

    private static let showControlsChords = [
        "\u{2303}\u{21E7}\u{2318}N", "\u{2303}\u{21E7}\u{2318}K", "\u{2303}\u{21E7}\u{2318}J",
    ]
    private static let presentingChords = [
        "\u{2303}\u{21E7}\u{2318}H", "\u{2303}\u{21E7}\u{2318}P", "\u{2303}\u{21E7}\u{2318}X",
    ]

    init() throws {
        try HaloFonts.registerBundledFonts()
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private static func lineCount(_ text: String, _ font: NSFont, width: CGFloat) -> Int {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 10_000), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
        return CFArrayGetCount(CTFrameGetLines(frame))
    }

    @Test func notchTitlesAndDetailsFitTheExpandedColumn() {
        let notices = NoticeFixtures.everyNotice()
        for notice in notices {
            let lines = [(notice.title, Self.titleFont), (notice.detail, Self.detailFont)]
            for case (let text?, let font) in lines {
                let measured = Self.width(text, font)
                #expect(measured <= Self.notchColumn, "\(notice.row): \(text) is \(measured) pt")
                if measured > Self.notchDefaultColumn {
                    print("NoticeCopyFit: \(notice.row) widens past 320 pt: \(text) (\(measured) pt)")
                }
            }
        }
    }

    @Test func floatingBarCardHoldsEveryP0ToP2OnTwoLines() {
        let notices = NoticeFixtures.everyNotice().filter { $0.tier <= .p2 }
        for notice in notices {
            #expect(Self.lineCount(notice.title, Self.titleFont, width: Self.barColumn) <= 2, "\(notice.row) title")
            if let detail = notice.detail {
                #expect(Self.lineCount(detail, Self.detailFont, width: Self.barColumn) <= 2, "\(notice.row) detail")
            }
        }
    }

    @Test func longAppAndDeviceNamesFitWithoutClippingTheNoticeSentence() throws {
        let app = "StudioX" + String(repeating: "W", count: 120) + "7"
        let device = "MicX" + String(repeating: "W", count: 120) + "9"
        let d1 = NoticeCatalog.d1(app: app)
        let d5 = NoticeCatalog.d5(app: app)
        let b2 = NoticeCatalog.b2(device: device)

        let appName = String(d1.title.dropFirst("Couldn't type into ".count).dropLast())
        let deviceName = String(try #require(b2.detail).dropLast(" stopped.".count))
        #expect(appName.hasPrefix("Stu"))
        #expect(appName.hasSuffix("7"))
        #expect(appName.contains("\u{2026}"))
        #expect(Self.width(appName, Self.titleFont) <= 176)
        #expect(deviceName.hasPrefix("MicX"))
        #expect(deviceName.hasSuffix("9"))
        #expect(deviceName.contains("\u{2026}"))
        #expect(Self.width(deviceName, Self.detailFont) <= 160)
        #expect(d5.title == "Halo can't type into \(appName).")
        #expect(b2.detail == "\(deviceName) stopped.")

        for notice in [d1, d5, b2] {
            #expect(Self.width(notice.title, Self.titleFont) <= Self.notchColumn)
            if let detail = notice.detail {
                #expect(Self.width(detail, Self.detailFont) <= Self.notchColumn)
            }
            let lines = FloatingBarFrame.noticeLines(for: notice)
            #expect(lines.title <= 2)
            #expect(lines.detail <= 2)
        }
        #expect(d1.announce.text.contains(app))
        #expect(d5.announce.text.contains(app))
        #expect(b2.announce.text.contains(device))
        for notice in [d1, NoticeCatalog.d13(app: app)] {
            let action = try #require(notice.action)
            #expect(Self.width(action.caption, Self.captionFont) <= Self.barColumn)
            #expect(action.caption.contains("\u{2026}"))
            #expect(action.verb == "Paste into \(app)")
        }
    }

    /// Everyday names are never cut, in the title or in the caption.
    @Test(arguments: ["Microsoft Word", "Microsoft Outlook", "Microsoft Teams", "Google Chrome", "Visual Studio Code"])
    func commonAppNamesAreWhole(app: String) throws {
        let d1 = NoticeCatalog.d1(app: app)
        let d5 = NoticeCatalog.d5(app: app)
        #expect(d1.title == "Couldn't type into \(app).")
        #expect(d5.title == "Halo can't type into \(app).")
        #expect(try #require(d1.action).caption == "Paste into \(app)")
        for notice in [d1, d5] {
            #expect(Self.width(notice.title, Self.titleFont) <= Self.notchColumn)
            #expect(FloatingBarFrame.noticeLines(for: notice).title <= 2)
        }
    }

    @Test func actionVerbsFitAsOneCaptionLine() {
        for notice in NoticeFixtures.everyNotice() {
            guard let verb = notice.action?.caption else { continue }
            #expect(Self.width(verb, Self.captionFont) <= Self.barColumn, "\(notice.row): \(verb)")
        }
    }

    @Test func metaRowsFitTheDial() {
        let app = NoticeFixtures.app
        var rows = [
            "Copied, not typed \u{00B7} \(app) \u{00B7} 14:02",
            "Saved to Dictations \u{00B7} 14:02",
            "Not inserted \u{00B7} 14:02",
            "Not transcribed \u{00B7} 14:02",
            "Not typed into a password field, not kept",
            "Listening \u{00B7} no text field, saving to Dictations",
            "Cancelled, not typed \u{00B7} 14:02",
            "Paste and Copy now use your words as spoken",
            "Paste and Copy now use Halo's cleanup",
            "Halo's menu bar icon is hidden behind the camera",
            "Change the microphone after this dictation",
            "Paste into \(app) \u{2303}\u{2318}V",
            "Paste as spoken into \(app)",
        ]
        rows += Self.presentingChords.map { "Presenting? \($0) hides Halo" }
        for chord in Self.showControlsChords {
            let tip = NoticeCatalog.t1(chord: chord)
            rows.append(tip.title)
            rows += [tip.detail].compactMap { $0 }
        }
        for row in rows {
            let measured = Self.width(row, Self.captionFont)
            #expect(measured <= Self.metaColumn, "\(row) is \(measured) pt")
        }
    }
}
