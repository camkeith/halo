import AppKit

/// Draws what attributes cannot in TextKit 2 (design D5, D8): the `sunken` lg 8 fill of
/// code and quote lines, sm 4 fills behind tags, code spans and highlights, and the 2 pt
/// `ink3` rule in the leading margin beside lines that hold text from outside Halo.
/// A custom layout fragment keeps the view on TextKit 2; nothing here uses a layout manager.
final class NoteLayoutFragment: NSTextLayoutFragment {
    /// The margin rule's distance left of the text container, inside the view's inset.
    static let ruleOffset: CGFloat = 10
    static let ruleWidth: CGFloat = 2

    /// Whether a paragraph has anything this fragment draws.
    static func needsDrawing(_ text: NSAttributedString) -> Bool {
        guard text.length > 0 else { return false }
        if text.attribute(.haloBlockDecoration, at: 0, effectiveRange: nil) != nil { return true }
        var found = false
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.haloInlineFill, in: whole) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        if found { return true }
        text.enumerateAttribute(.haloTaint, in: whole) { value, _, stop in
            if let raw = value as? String, raw != EditorTaint.firstParty.rawValue {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private var paragraphText: NSAttributedString? { (textElement as? NSTextParagraph)?.attributedString }

    private var containerWidth: CGFloat {
        textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
    }

    override var renderingSurfaceBounds: CGRect {
        let frame = layoutFragmentFrame
        let margin = CGRect(
            x: -frame.minX - Self.ruleOffset - Self.ruleWidth, y: 0,
            width: containerWidth + Self.ruleOffset + Self.ruleWidth + 2, height: frame.height)
        var bounds = super.renderingSurfaceBounds.union(margin)
        if let text = paragraphText, let rect = blockFillRect(text, at: .zero) { bounds = bounds.union(rect) }
        return bounds
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if let text = paragraphText, text.length > 0 {
            context.saveGState()
            drawBlockFill(text, at: point, in: context)
            drawInlineFills(text, at: point, in: context)
            drawTaintRule(text, at: point, in: context)
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }

    /// The block fill's rectangle in drawing coordinates. In source mode it is the whole
    /// fragment. In the Reading view (`.haloBlockPadding`) a rounded edge sits `padding` outside
    /// the text lines, inside the paragraph spacing, so the fill never covers the gap to the
    /// next block, and a square edge runs to the fragment's edge to meet the next paragraph.
    private func blockFillRect(_ text: NSAttributedString, at point: CGPoint) -> CGRect? {
        guard let raw = text.attribute(.haloBlockDecoration, at: 0, effectiveRange: nil) as? String,
            let decoration = NoteBlockDecoration(rawValue: raw)
        else { return nil }
        let frame = layoutFragmentFrame
        var top: CGFloat = 0
        var bottom = frame.height
        if let padding = text.attribute(.haloBlockPadding, at: 0, effectiveRange: nil) as? CGFloat,
            let first = textLineFragments.first, let last = textLineFragments.last
        {
            if decoration.roundsTop { top = first.typographicBounds.minY - padding }
            if decoration.roundsBottom { bottom = last.typographicBounds.maxY + padding }
        }
        return CGRect(x: point.x - frame.minX, y: point.y + top, width: containerWidth, height: bottom - top)
    }

    private func drawBlockFill(_ text: NSAttributedString, at point: CGPoint, in context: CGContext) {
        guard let raw = text.attribute(.haloBlockDecoration, at: 0, effectiveRange: nil) as? String,
            let decoration = NoteBlockDecoration(rawValue: raw), let rect = blockFillRect(text, at: point)
        else { return }
        let radius = HaloTokens.Radius.lg
        var corners: CACornerMask = []
        if decoration.roundsTop { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if decoration.roundsBottom { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        context.setFillColor(HaloTokens.Color.sunken.nsColor.cgColor)
        context.addPath(Self.path(rect, radius: radius, corners: corners))
        context.fillPath()
    }

    private func drawInlineFills(_ text: NSAttributedString, at point: CGPoint, in context: CGContext) {
        text.enumerateAttribute(.haloInlineFill, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let raw = value as? String, let fill = NoteInlineFill(rawValue: raw), range.length > 0 else { return }
            context.setFillColor(fill.color.cgColor)
            for rect in rects(for: range, at: point) {
                let padded = rect.insetBy(dx: -HaloTokens.Spacing.xxs, dy: 0)
                context.addPath(
                    CGPath(
                        roundedRect: padded, cornerWidth: HaloTokens.Radius.sm, cornerHeight: HaloTokens.Radius.sm,
                        transform: nil))
                context.fillPath()
            }
        }
    }

    private func drawTaintRule(_ text: NSAttributedString, at point: CGPoint, in context: CGContext) {
        let frame = layoutFragmentFrame
        context.setFillColor(HaloTokens.Color.ink3.nsColor.cgColor)
        for line in textLineFragments where Self.isForeign(text, line.characterRange) {
            let bounds = line.typographicBounds
            context.fill(
                CGRect(
                    x: point.x - frame.minX - Self.ruleOffset, y: point.y + bounds.minY, width: Self.ruleWidth,
                    height: bounds.height))
        }
    }

    static func isForeign(_ text: NSAttributedString, _ range: NSRange) -> Bool {
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        guard clamped.length > 0 else { return false }
        var foreign = false
        text.enumerateAttribute(.haloTaint, in: clamped) { value, _, stop in
            if let raw = value as? String, raw != EditorTaint.firstParty.rawValue {
                foreign = true
                stop.pointee = true
            }
        }
        return foreign
    }

    /// One rectangle per line the range covers, in drawing coordinates.
    private func rects(for range: NSRange, at point: CGPoint) -> [CGRect] {
        var rects: [CGRect] = []
        for line in textLineFragments {
            let lineRange = line.characterRange
            let overlap = NSIntersectionRange(range, lineRange)
            guard overlap.length > 0 else { continue }
            let bounds = line.typographicBounds
            let start = line.locationForCharacter(at: overlap.location).x
            let end = line.locationForCharacter(at: overlap.location + overlap.length).x
            rects.append(
                CGRect(
                    x: point.x + bounds.minX + start, y: point.y + bounds.minY, width: end - start,
                    height: bounds.height))
        }
        return rects
    }

    static func path(_ rect: CGRect, radius: CGFloat, corners: CACornerMask) -> CGPath {
        let path = CGMutablePath()
        let tl = corners.contains(.layerMinXMinYCorner) ? radius : 0
        let tr = corners.contains(.layerMaxXMinYCorner) ? radius : 0
        let br = corners.contains(.layerMaxXMaxYCorner) ? radius : 0
        let bl = corners.contains(.layerMinXMaxYCorner) ? radius : 0
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + tr),
            radius: tr)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(
            tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - br, y: rect.maxY),
            radius: br)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bl),
            radius: bl)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + tl, y: rect.minY),
            radius: tl)
        path.closeSubpath()
        return path
    }
}

/// Hands TextKit 2 a `NoteLayoutFragment` for paragraphs that need one.
final class NoteLayoutDelegate: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        if let paragraph = textElement as? NSTextParagraph, NoteLayoutFragment.needsDrawing(paragraph.attributedString)
        {
            return NoteLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}
