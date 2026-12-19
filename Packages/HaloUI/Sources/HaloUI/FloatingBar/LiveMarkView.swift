import AppKit
import SwiftUI

/// The live Halo mark, shared by the floating bar and the onboarding plate, so the two cannot drift. It draws
/// `FloatingBarModel` at any ribbon height and fills the frame its caller proposes. The level closure is read on a
/// display link while listening and is not observed by SwiftUI.
///
/// Reduce Motion (the system setting or the model's flag) picks the rendition: at the bar's 18 pt ribbon the bar's
/// glyph stills; at any other height the live ribbon per state (the level fill stepping without easing, writing the
/// matte gold ribbon, ready the lower lobe with no turn, paused and failed ink-3), each state change a 120 ms
/// crossfade. The mark resolves its colours from the SwiftUI colour scheme, so a forced-dark plate draws Lydite
/// colours inside a light window.
public struct LiveMarkView: View {
    enum Rendition: Equatable {
        case glyphStills
        case reduced
        case live
    }

    private let model: FloatingBarModel
    private let level: @MainActor () -> Double
    private let ribbonHeight: CGFloat
    private let rehearsal: Bool
    private let trace: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    public init(
        model: FloatingBarModel, level: @escaping @MainActor () -> Double, ribbonHeight: CGFloat = 18,
        rehearsal: Bool = false, trace: Int = 0
    ) {
        self.trace = trace
        self.model = model
        self.level = level
        self.ribbonHeight = ribbonHeight
        self.rehearsal = rehearsal
    }

    static func rendition(ribbonHeight: CGFloat, reduceMotion: Bool) -> Rendition {
        guard reduceMotion else { return .live }
        return ribbonHeight == HourglassSamples.canvas ? .glyphStills : .reduced
    }

    public var body: some View {
        switch Self.rendition(ribbonHeight: ribbonHeight, reduceMotion: reduceMotion || model.reduceMotion) {
        case .glyphStills:
            ReducedMotionMark(
                kind: model.kind, dark: colorScheme == .dark,
                tint: HourglassPalette.of(rehearsal: rehearsal).stillTint(for: model.kind))
        case .reduced:
            reducedMark
        case .live:
            HourglassMark(model: model, level: level, ribbonHeight: ribbonHeight, rehearsal: rehearsal, trace: trace)
        }
    }

    /// One view per state, so each change is an opacity crossfade and never an eased transform.
    private var reducedMark: some View {
        var still = model
        still.reduceMotion = true
        let token = ReducedMotionMark.token(model.kind, dark: colorScheme == .dark)
        return ZStack {
            HourglassMark(model: still, level: level, ribbonHeight: ribbonHeight, rehearsal: rehearsal)
                .id(token)
                .transition(.opacity)
        }
        .animation(.easeOut(duration: FloatingBarMotion.reduceMotion), value: token)
    }
}

/// Reduce Motion stills. Listening, writing, ready and paused crossfade over 120 ms.
/// The panel's show and hide are not the only opacity.
struct ReducedMotionMark: View {
    var kind: FloatingBarKind
    var dark: Bool
    var tint: ColorToken?

    var body: some View {
        let token = Self.token(kind, dark: dark)
        ZStack {
            if let image = FloatingBarGlyph.image(for: kind, dark: dark) {
                still(image)
                    .frame(width: 28, height: 28)
                    .id(token)
                    .transition(.opacity)
            }
        }
        .frame(width: 28, height: 28)
        .animation(.easeOut(duration: FloatingBarMotion.reduceMotion), value: token)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func still(_ image: NSImage) -> some View {
        if let tint {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .foregroundStyle(tint.color)
        } else {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
        }
    }

    static func token(_ kind: FloatingBarKind, dark: Bool) -> String {
        let appearance = dark ? "dark" : "light"
        switch kind.glyphKind {
        case .listening(let labeled): return "listening-\(labeled)-\(appearance)"
        case .writing(let labeled): return "writing-\(labeled)-\(appearance)"
        case .ready(let labeled): return "ready-\(labeled)-\(appearance)"
        case .paused(let labeled): return "paused-\(labeled)-\(appearance)"
        case .notice, .meetingNotice: return "notice-\(appearance)"
        case .hidden, .meeting: return "hidden-\(appearance)"
        }
    }
}

/// Hosts `HourglassMarkView`. It sets the view's appearance from the SwiftUI colour scheme, which a scheme override
/// does not reliably pass to a hosted `NSView`.
struct HourglassMark: NSViewRepresentable {
    var model: FloatingBarModel
    var level: @MainActor () -> Double
    var ribbonHeight: CGFloat = HourglassSamples.canvas
    var rehearsal = false
    /// The undrawn ribbon's opacity while gold: the bar's token, or `island.ghostOpacity` on black
    /// (improve-notch-island D11).
    var ghostOpacity: CGFloat = FloatingBarMotion.ghostOpacity
    /// The warmup draw-on's start while the notch waits for the first audio (improve-notch-island).
    var warmingSince: TimeInterval? = nil
    var meterActivity: NotchMeterActivity? = nil
    /// Each increase draws the figure-eight once in ink (add-small-requests D5).
    var trace = 0

    func makeNSView(context: Context) -> HourglassMarkView {
        let view = HourglassMarkView(frame: .zero)
        configure(view, context: context)
        return view
    }

    func updateNSView(_ view: HourglassMarkView, context: Context) {
        configure(view, context: context)
    }

    private func configure(_ view: HourglassMarkView, context: Context) {
        view.appearance = Self.appearance(context.environment)
        view.ribbonHeight = ribbonHeight
        view.rehearsal = rehearsal
        view.level = level
        view.meterActivity = meterActivity
        view.ghostOpacity = ghostOpacity
        view.apply(model, warmingSince: warmingSince)
        view.traceCount = trace
    }

    /// Increase Contrast keeps its high-contrast variant of the forced appearance.
    private static func appearance(_ environment: EnvironmentValues) -> NSAppearance? {
        let dark = environment.colorScheme == .dark
        let plain: NSAppearance.Name = dark ? .darkAqua : .aqua
        guard environment.colorSchemeContrast == .increased else { return NSAppearance(named: plain) }
        let high: NSAppearance.Name = dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
        return NSAppearance(named: high) ?? NSAppearance(named: plain)
    }
}
