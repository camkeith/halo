#if DEBUG
    import AppKit
    import HaloUI
    import QuartzCore

    /// The Debug axis check (improve-notch-island D5, task 8.7): under `-HaloNotchOverlay YES` the panel draws a 1 pt
    /// magenta stroke on the predicted housing and a 1 pt cyan stroke 1 pt outside the target silhouette, and the
    /// panel can be captured (`sharingType = .readOnly`), so a screenshot shows whether the hull sits on the camera.
    @MainActor final class NotchOverlay {
        private let housing = CAShapeLayer()
        private let outline = CAShapeLayer()

        init(in view: NSView) {
            for layer in [housing, outline] {
                layer.fillColor = nil
                layer.lineWidth = 1
                layer.zPosition = 10
                layer.actions = ["path": NSNull()]
                view.layer?.addSublayer(layer)
            }
            housing.strokeColor = NSColor.magenta.cgColor
            outline.strokeColor = NSColor.cyan.cgColor
        }

        /// Both strokes in the flipped panel's coordinates.
        func update(metrics: NotchMetrics, target: NotchShape) {
            let size = IslandPanelSpec.panelSize(metrics: metrics)
            var transform = NotchHullLayer.transform(metrics: metrics, panelSize: size)
            let box = CGRect(x: -metrics.n / 2, y: 0, width: metrics.n, height: metrics.h).insetBy(dx: 0.5, dy: 0.5)
            housing.path = CGPath(rect: box, transform: &transform)
            let shape = SilhouettePath.make(w: target.w, d: target.d, e: target.e, r: target.r, metrics: metrics)
            // Grown by 1 pt, then stroked on its edge: the line sits just outside the silhouette.
            let grown = shape.union(shape.copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 10))
            outline.path = grown.copy(using: &transform)
        }
    }

    /// `-HaloNotchFixture <state>` (task 8.7): one held state, named as task 15.1's entries without the `notch-`
    /// prefix (`capture-listening-low`). Task 15.1's snapshot fixtures extend this table.
    enum NotchHeldFixture {
        /// The launch argument's state, or nil.
        static var requested: String? { UserDefaults.standard.string(forKey: "HaloNotchFixture") }

        /// The input level a held capture shows (dBFS).
        static func level(_ name: String) -> Double {
            name.hasSuffix("-high") ? -12 : -42
        }

        /// The shape and content for a name, or nil for a name this table does not know.
        static func state(_ name: String, metrics: NotchMetrics) -> NotchContentState? {
            let now = Date()
            func wing(_ kind: FloatingBarKind, fill: CGFloat, streak: Bool = false) -> NotchContentState.Leading {
                .live(FloatingBarModel(kind: kind, fill: fill, showStreak: streak, startedAt: now))
            }
            func notice(_ notice: HaloNotice, expanded: Bool) -> NotchContentState {
                let shape: NotchShapeState =
                    expanded ? .notice(width: noticeWidth(notice)) : .compactNotice(hovered: false)
                return NotchContentState(
                    metrics: metrics, shape: shape, leading: .still(badge: notice.role),
                    trailing: notice.trailing.map(trailing), body: expanded ? .notice(notice) : .none)
            }
            func dial(withText: Bool) -> NotchContentState {
                let inputs = DialInputs(
                    layout: .rest,
                    lastDictation: withText
                        ? LastDictationInput(
                            status: .pasteable(prefix: nil), destination: "Notes", time: "14:02",
                            endedAt: now.timeIntervalSinceReferenceDate)
                        : nil,
                    now: now.timeIntervalSinceReferenceDate)
                let shape = NotchShapeState.dial(withText: withText)
                return NotchContentState(
                    metrics: metrics, shape: shape, leading: .still(badge: nil),
                    body: .dial(
                        .init(
                            slots: DialCatalog.slots(for: inputs), meta: .text(DialCatalog.metaRow(for: inputs)),
                            text: withText ? "Send the draft to Priya before the review on Thursday." : nil,
                            hallmark: withText
                                ? .init(
                                    text: "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 0.38 s",
                                    help:
                                        "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 0.38 s \u{00B7} cleaned up by S1-mini"
                                )
                                : nil)))
            }
            switch name {
            case "aware":
                return NotchContentState(metrics: metrics, shape: .aware(notice: false))
            case "aware-p2":
                let h1 = NoticeCatalog.h1()
                return NotchContentState(
                    metrics: metrics, shape: .aware(notice: true), leading: .still(badge: h1.role),
                    trailing: h1.trailing.map(trailing))
            case "capture-warming", "capture-listening-low", "capture-listening-high":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: false),
                    leading: wing(.listening(labeled: false), fill: name.hasSuffix("-high") ? 0.8 : 0.25))
            case "capture-no-input":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: false),
                    leading: wing(.listening(labeled: false), fill: 0), trailing: .symbol("mic.slash"))
            case "capture-paused":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: false),
                    leading: wing(.paused(labeled: false), fill: 0.3),
                    trailing: .text("0:07"))
            case "capture-writing":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: false),
                    leading: wing(.writing(labeled: false), fill: 0.3, streak: true))
            case "capture-ready":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: false),
                    leading: wing(.ready(labeled: false), fill: 1),
                    trailing: .text("0.38 s"))
            case "capture-hover":
                return NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: true),
                    leading: wing(.listening(labeled: false), fill: 0.4), trailing: .symbol("character.cursor.ibeam"),
                    trailingLifted: true)
            case "notice-compact-info": return notice(NoticeCatalog.d2(), expanded: false)
            case "notice-compact-warning": return notice(NoticeCatalog.d6(), expanded: false)
            case "notice-compact-error": return notice(NoticeCatalog.d11(), expanded: false)
            case "notice-d1-word": return notice(NoticeCatalog.d1(app: "Microsoft Word"), expanded: true)
            case "notice-b1": return notice(NoticeCatalog.b1(), expanded: true)
            case "notice-c2": return notice(NoticeCatalog.c2(), expanded: false)
            case "dial": return dial(withText: true)
            case "dial-short": return dial(withText: false)
            default: return nil
            }
        }

        static func noticeWidth(_ notice: HaloNotice) -> CGFloat {
            let title = (notice.title as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium)
            ])
            let detail = ((notice.detail ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]
            )
            return NotchLayout.noticeWidth(title: title.width, detail: detail.width)
        }

        private static func trailing(_ trailing: HaloNotice.Trailing) -> NotchContentState.Trailing {
            switch trailing {
            case .symbol(let name): .symbol(name)
            case .figure(let text): .text(text)
            }
        }
    }
#endif
