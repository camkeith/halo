import AppKit
import SwiftUI

/// A provenance hallmark (DESIGN.md "Shapes", "Elevation & Depth", "Meeting detail"): a 20 pt cartouche with
/// 2 pt chamfered corners, `sunken` fill and a 1 pt debossed inner shadow, holding the 14 pt small mark, an
/// 8 pt gap and the text in Martian Mono `goldInk`. Place first, so no digit sits next to the mark. It lands
/// with the stamp (scale 1.04 to 1.0), or a fade under Reduce Motion.
public struct HallmarkView: View {
    private let text: String
    private let compact: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    @MainActor private static let darkMark = HaloBrand.smallMark(dark: true)
    @MainActor private static let lightMark = HaloBrand.smallMark(dark: false)

    private static let condensed: TypeStyle = {
        let meta = HaloTokens.Typography.monoMeta
        return TypeStyle(
            face: meta.face, size: meta.size, lineHeight: meta.lineHeight, weight: meta.weight, wght: meta.wght,
            wdth: 75, tracking: meta.tracking, textStyle: meta.textStyle)
    }()

    /// `compact` is for the onboarding plate's ledger, whose column (220 pt) is narrower than a full hallmark
    /// (about 249 pt): it leaves out the small mark, since the glossy mark above signs the plate, and sets the
    /// text at Martian Mono's narrowest width, the same face and size, so nothing is truncated or below 11 pt.
    public init(text: String, compact: Bool = false) {
        self.text = text
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: HaloTokens.Spacing.sm) {
            if !compact, let mark = colorScheme == .dark ? Self.darkMark : Self.lightMark {
                Image(nsImage: mark)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
            }
            Text(text)
                .haloTextStyle(compact ? Self.condensed : HaloTokens.Typography.monoMeta)
                .foregroundStyle(HaloTokens.Color.goldInk.color)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs)
        .frame(height: 20)
        .background {
            ChamferedRectangle(cut: HaloTokens.Radius.xs)
                .fill(
                    HaloTokens.Color.sunken.color
                        .shadow(.inner(color: .black.opacity(0.10), radius: 0, x: 0, y: 1))
                )
        }
        .scaleEffect(landed || reduceMotion ? 1 : 1.04)
        .opacity(landed || !reduceMotion ? 1 : 0)
        .onAppear {
            let duration = reduceMotion ? HaloTokens.Motion.reduceMotionFade : HaloTokens.Motion.stamp
            withAnimation(.easeOut(duration: duration)) { landed = true }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// A rectangle with its corners cut at 45 degrees: the hallmark's stamped-metal shape (DESIGN.md "Shapes").
struct ChamferedRectangle: Shape {
    let cut: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = min(cut, rect.width / 2, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + c, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - c, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + c))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c))
        path.addLine(to: CGPoint(x: rect.maxX - c, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + c, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - c))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c))
        path.closeSubpath()
        return path
    }
}
