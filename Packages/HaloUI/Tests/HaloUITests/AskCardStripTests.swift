import AppKit
import SwiftUI
import Testing

@testable import HaloUI

/// The composer's card strip and its cards (composer spec R2.7, R2.8, R2.10).
@Suite @MainActor struct AskCardStripTests {
    static let pdf = AskCardInput(
        id: "pdf", kind: .file, name: "Q3 plan.pdf", typeName: "PDF", detail: "14 pages", symbol: "doc.richtext")
    static let image = AskCardInput(id: "img", kind: .image, name: "Whiteboard.png", typeName: "Image", symbol: "photo")
    static let pasted = AskCardInput(
        id: "paste", kind: .pasted, name: "Pasted text", typeName: "Text",
        firstLine: "Pricing review notes from Tuesday", wordCount: 214, symbol: "text.alignleft")

    private func strip(_ cards: [AskCardInput], reduceMotion: Bool = true) -> AskCardStripView {
        let view = AskCardStripView(frame: NSRect(x: 0, y: 0, width: 600, height: AskCardStrip.height(for: cards)))
        view.update(
            cards: cards, removable: true, appearance: AskAppearance(reduceMotion: reduceMotion),
            actions: AskCardActions())
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test func addingACardLeavesExistingCardViewsUnchanged() {
        let view = strip([Self.pdf])
        let first = view.cardView(id: "pdf")
        #expect(first != nil)
        view.update(
            cards: [Self.pdf, Self.image], removable: true, appearance: AskAppearance(), actions: AskCardActions())
        #expect(view.cardView(id: "pdf") === first)
        #expect(first?.alphaValue == 1)
        let second = view.cardView(id: "img")
        #expect(second != nil)
        view.update(
            cards: [Self.pdf, Self.image, Self.pasted], removable: true, appearance: AskAppearance(reduceMotion: true),
            actions: AskCardActions())
        #expect(view.cardView(id: "pdf") === first)
        #expect(view.cardView(id: "img") === second)
        // Removing one leaves the others in place, not rebuilt.
        view.update(
            cards: [Self.pdf, Self.pasted], removable: true, appearance: AskAppearance(reduceMotion: true),
            actions: AskCardActions())
        #expect(view.cardView(id: "pdf") === first)
        #expect(view.cardView(id: "img") == nil)
    }

    @Test func overflowFadesOnlyTheEdgesThatHideCards() {
        let fits = strip([Self.pdf])
        #expect(fits.edgeFades == (false, false))
        let many = (0..<6).map { index in
            AskCardInput(id: "f\(index)", kind: .file, name: "File \(index).pdf", typeName: "PDF", symbol: "doc")
        }
        let view = strip(many)
        // Adding scrolls to the newest card, so the first ones are cut at the leading edge and fade there.
        #expect(view.edgeFades == (true, false))
    }

    @Test func cardsKeepFixedFramesInOneRow() {
        let view = strip([Self.pdf, Self.image, Self.pasted])
        let frames = ["pdf", "img", "paste"].compactMap { view.cardView(id: $0)?.frame }
        #expect(frames.count == 3)
        let room = AskPreviewCard.badgeRoom
        #expect(
            frames.map(\.size) == [
                CGSize(width: 216 + room, height: 64 + room), CGSize(width: 64 + room, height: 64 + room),
                CGSize(width: 216 + room, height: 64 + room),
            ])
        #expect(Set(frames.map(\.minY)).count == 1)
        #expect(abs(frames[0].minX - 16) < 0.01)
        #expect(abs(frames[1].minX - (16 + 216 + 8)) < 0.01, "\(frames[1].minX)")
        #expect(Self.image.size == CGSize(width: 64, height: 64))
        #expect(Self.pdf.size == CGSize(width: 216, height: 64))
    }

    @Test func theStripIsClosedOrSeventyTwoTall() {
        #expect(AskCardStrip.height(for: []) == 0)
        #expect(AskCardStrip.height(for: [Self.pdf]) == 72)
        #expect(AskCardStrip.height(for: Array(repeating: Self.pdf, count: 10)) == 72)
    }

    @Test func labelsReadTheCard() {
        #expect(Self.pdf.accessibilityLabel == "Attachment, Q3 plan.pdf, PDF, 14 pages")
        #expect(Self.pdf.meta == "PDF · 14 pages")
        #expect(Self.pasted.accessibilityLabel == "Pasted text, 214 words, starts: Pricing review notes from Tuesday")
        #expect(Self.pasted.meta == "214 words")
        var unreadable = Self.pdf
        unreadable.name = "Model.sketch"
        unreadable.typeName = "Sketch"
        unreadable.unreadable = true
        #expect(unreadable.meta == "Can't read this kind of file")
        #expect(unreadable.accessibilityLabel == "Attachment, Model.sketch, Sketch, Can't read this kind of file")
    }

    @Test func longNamesAreCutAtWordBoundaries() {
        let font = NSFont.systemFont(ofSize: 13)
        let name = "Quarterly planning notes for the pricing review with every regional team lead.pdf"
        let fitted = AskCardText.fit(name, width: AskPreviewCard.textWidth, lines: 2, font: font, lineHeight: 16)
        #expect(fitted != name)
        #expect(fitted.hasSuffix("…"))
        let kept = String(fitted.dropLast())
        #expect(name.hasPrefix(kept))
        // The cut falls after a whole word: the next character in the full name is not a letter.
        let next = name[name.index(name.startIndex, offsetBy: kept.count)]
        #expect(!next.isLetter)
        #expect(
            AskCardText.fit("Q3 plan.pdf", width: AskPreviewCard.textWidth, lines: 2, font: font, lineHeight: 16)
                == "Q3 plan.pdf")
    }

    @Test func reduceMotionAddsCardsWithoutAFade() {
        let view = strip([Self.pdf], reduceMotion: true)
        #expect(view.cardView(id: "pdf")?.alphaValue == 1)
    }
}
