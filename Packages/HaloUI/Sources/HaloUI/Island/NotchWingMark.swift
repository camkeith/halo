import SwiftUI

#if DEBUG
    import AppKit
#endif

/// The leading wing's live mark (improve-notch-island D11): the floating bar's thick hourglass and its
/// renditions, over the island's 45 percent ghost on black. A seam with `LiveMarkView`'s call shape plus
/// `ghostOpacity`, because `onboarding-live-mark` had not merged when this change started; after that merge the
/// body becomes `LiveMarkView(model:level:ribbonHeight:ghostOpacity:)` and this view goes.
///
/// Reduce Motion (the system setting or the model's flag) draws the bar's glyph stills with their 120 ms
/// crossfade. The ribbon is drawn at 18 pt; another `ribbonHeight` scales the same drawing.
public struct NotchWingMark: View {
    #if DEBUG
        @_spi(NotchDiagnostics) public static func hasRunningDisplayLink(in view: NSView) -> Bool {
            if let mark = view as? HourglassMarkView { return mark.hasRunningDisplayLink }
            return view.subviews.contains { hasRunningDisplayLink(in: $0) }
        }
    #endif

    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let ribbonHeight: CGFloat
    private let ghostOpacity: CGFloat
    private let warmingSince: TimeInterval?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(
        model: FloatingBarModel, level: @escaping @MainActor () -> Double, ribbonHeight: CGFloat = 18,
        ghostOpacity: CGFloat = FloatingBarMotion.ghostOpacity, warmingSince: TimeInterval? = nil
    ) {
        self.model = model
        self.level = level
        self.ribbonHeight = ribbonHeight
        self.ghostOpacity = ghostOpacity
        self.warmingSince = warmingSince
    }

    /// The bar's 18 pt ribbon sits in a 28 pt well; the wing keeps that proportion.
    private var side: CGFloat { 28 * ribbonHeight / HourglassSamples.canvas }

    public var body: some View {
        Group {
            if reduceMotion || model.reduceMotion {
                ReducedMotionMark(kind: model.kind, dark: colorScheme == .dark)
            } else {
                HourglassMark(model: model, level: level, ghostOpacity: ghostOpacity, warmingSince: warmingSince)
                    .frame(width: 28, height: 28)
            }
        }
        .scaleEffect(ribbonHeight / HourglassSamples.canvas)
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
