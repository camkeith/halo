import SwiftUI

#if DEBUG
    import AppKit
#endif

/// The capture gate and its wake, shared with the live wing without a HaloPlatform dependency.
@MainActor public final class NotchMeterActivity {
    let gateOpen: @MainActor () -> Bool
    var onWake: (@MainActor () -> Void)?

    public init(gateOpen: @escaping @MainActor () -> Bool) { self.gateOpen = gateOpen }

    public func wake() { onWake?() }
}

/// The leading wing's live mark (improve-notch-island D11): the floating bar's thick hourglass and its
/// renditions, over the island's 45 percent ghost on black. A seam with `LiveMarkView`'s call shape plus
/// `ghostOpacity`, because `onboarding-live-mark` had not merged when this change started; after that merge the
/// body becomes `LiveMarkView(model:level:ribbonHeight:ghostOpacity:)` and this view goes.
///
/// Reduce Motion (the system setting or the model's flag) draws the bar's glyph stills with their 120 ms
/// crossfade. The ribbon is drawn at 18 pt; another `ribbonHeight` scales the same drawing.
public struct NotchWingMark: View {
    #if DEBUG
        @TaskLocal private static var systemReduceMotionOverride: Bool?

        /// Selects the system-motion input for a synchronous renderer test without changing machine settings.
        @_spi(NotchDiagnostics) public static func withSystemReduceMotionOverride<Result>(
            _ reduced: Bool, perform: () throws -> Result
        ) rethrows -> Result {
            try $systemReduceMotionOverride.withValue(reduced, operation: perform)
        }

        @_spi(NotchDiagnostics) public static func hasRunningDisplayLink(in view: NSView) -> Bool {
            if let mark = view as? HourglassMarkView { return mark.hasRunningDisplayLink }
            return view.subviews.contains { hasRunningDisplayLink(in: $0) }
        }

        @_spi(NotchDiagnostics) public static func sampleMeterFrame(in view: NSView, at time: TimeInterval) {
            if let mark = view as? HourglassMarkView {
                mark.sampleMeterFrame(at: time)
            } else {
                for child in view.subviews { sampleMeterFrame(in: child, at: time) }
            }
        }
    #endif

    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let ribbonHeight: CGFloat
    private let ghostOpacity: CGFloat
    private let warmingSince: TimeInterval?
    private let meterActivity: NotchMeterActivity?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(
        model: FloatingBarModel, level: @escaping @MainActor () -> Double, ribbonHeight: CGFloat = 18,
        ghostOpacity: CGFloat = FloatingBarMotion.ghostOpacity, warmingSince: TimeInterval? = nil,
        meterActivity: NotchMeterActivity? = nil
    ) {
        self.model = model
        self.level = level
        self.ribbonHeight = ribbonHeight
        self.ghostOpacity = ghostOpacity
        self.warmingSince = warmingSince
        self.meterActivity = meterActivity
    }

    /// The bar's 18 pt ribbon sits in a 28 pt well; the wing keeps that proportion.
    private var side: CGFloat { 28 * ribbonHeight / HourglassSamples.canvas }

    private var systemReduceMotion: Bool {
        #if DEBUG
            if let override = Self.systemReduceMotionOverride { return override }
        #endif
        return reduceMotion
    }

    public var body: some View {
        Group {
            if systemReduceMotion || model.reduceMotion {
                ReducedMotionMark(kind: model.kind, dark: colorScheme == .dark)
            } else {
                HourglassMark(
                    model: model, level: level, ghostOpacity: ghostOpacity, warmingSince: warmingSince,
                    meterActivity: meterActivity
                )
                .frame(width: 28, height: 28)
            }
        }
        .scaleEffect(ribbonHeight / HourglassSamples.canvas)
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}
