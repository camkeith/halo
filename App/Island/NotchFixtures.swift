#if DEBUG
    import AppKit
    import HaloCore
    import HaloUI
    import QuartzCore

    /// The notch's fixed states (improve-notch-island D22, task 15.1): one table feeds `-HaloNotchFixture <state>`
    /// (the live panel holds the state, task 8.7) and `make snapshots`, where each state is one window holding a
    /// menu bar backdrop and the production `NotchPanelContent`, placed by the same layout call and transform as
    /// the live panel. States are built from the renderer's own inputs (the catalogs, `DialCatalog`, `NotchShelf`,
    /// `NotchLayout` and `IslandHost`'s static helpers). Fixed content only, never the user's data.
    @MainActor enum NotchFixtures {
        /// The launch argument's state, or nil.
        static var requested: String? { UserDefaults.standard.string(forKey: "HaloNotchFixture") }

        private static var deviceCanvas: LiveNotchCanvas?

        /// Hold a real panel without starting dictation, the model store or onboarding.
        static func runIfRequested() -> Bool {
            guard let name = requested else { return false }
            let receipt = showOnDevice(name, liveMetrics: IslandLiveLink.deviceFixtureMetrics()) { state in
                let level = level(name)
                let canvas = LiveNotchCanvas(
                    metrics: state.metrics, level: { level }, actions: NotchContentActions(), sensor: { _ in })
                canvas.commit(state, target: target(name, state: state), spring: nil, at: CACurrentMediaTime())
                if showsCue(name) { canvas.panel.content.hull.showCueStill(highContrast: state.increaseContrast) }
                deviceCanvas = canvas
            }
            HaloLog.ui.notice("\(receipt, privacy: .public)")
            return true
        }

        static func showOnDevice(
            _ name: String, liveMetrics: NotchMetrics?, render: (NotchContentState) -> Void
        ) -> String {
            guard let metrics = liveMetrics, metrics.allowsIsland else {
                return "notch fixture unavailable: no eligible built-in screen"
            }
            guard let state = state(name, metrics: metrics) else { return "notch fixture unknown" }
            render(state)
            return IslandHost.metricsLine(metrics, prefix: "notch fixture source=live-built-in")
        }

        /// Every state, in snapshot order; each is registered as `notch-<name>`.
        static let names = [
            "aware", "aware-p2", "capture-warming", "capture-listening-low", "capture-language",
            "capture-listening-high",
            "capture-no-input", "capture-paused", "capture-writing", "capture-ready", "capture-hover",
            "capture-hover-m0", "capture-hover-reduced", "notice-compact-info", "notice-compact-warning",
            "notice-compact-error", "notice-hover", "notice-hover-m0", "notice-hover-reduced", "notice-d1-word",
            "notice-d5", "notice-m4-wide", "notice-b1", "notice-d9", "notice-d12", "dial", "dial-caption",
            "dial-short", "dial-password", "dial-outcome-d1", "dial-outcome-d2", "dial-outcome-d6", "dial-outcome-d10",
            "dial-capturing-toggle", "dial-capturing-ptt", "dial-writing", "dial-getting-ready", "dial-figure-download",
            "dial-figure-p2", "dial-figure-unseen-p1", "dial-pinned-focus", "dial-presenting-hint", "dial-undone",
            "dial-outcome-cancelled", "notice-d13", "notice-t1-tip", "notice-c2", "hub-focus-copy", "hub-3", "hub-2",
            "hub-text-off", "hub-held-rows", "badges-9", "badges-11", "full-screen-aware", "capture-ready-cue",
            "dial-cue", "dial-quick-ask", "membrane-near", "membrane-close", "membrane-side", "membrane-contrast",
            "command-listening", "meeting-recording", "meeting-paused", "meeting-settled", "meeting-settled-paused",
            "meeting-dictating", "meeting-hover-m0", "meeting-recording-reduced", "meeting-settled-contrast",
            "dial-meeting", "dial-meeting-paused", "dial-meeting-pinned", "dial-meeting-captions", "dial-record",
            "dial-record-offer",
        ]

        /// The membrane states' pointer, shape-local (add-notch-membrane M18): 36 pt below the housing centre (c 0.5,
        /// A 3.5), at (−40, 50) (c 0.84, A 5.9) and in the menu bar at (128.5, 15) (A 1.27, leaning right).
        static func membranePointer(_ name: String, metrics: NotchMetrics) -> CGPoint? {
            switch name {
            case "membrane-near", "membrane-contrast": CGPoint(x: 0, y: metrics.h + 36)
            case "membrane-close": CGPoint(x: -40, y: 50)
            case "membrane-side": CGPoint(x: 128.5, y: 15)
            default: nil
            }
        }

        /// The hull's target for a state: the membrane's for a pointer, otherwise the layout's.
        static func target(_ name: String, state: NotchContentState) -> NotchShape {
            if let pointer = membranePointer(name, metrics: state.metrics) {
                return NotchMembrane.target(pointer: pointer, metrics: state.metrics)
            }
            return NotchLayout.target(state.shape, metrics: state.metrics)
        }

        /// The `-cue` states hold the toast cue's held frame over their base state (add-app-notification-toasts D9).
        static func showsCue(_ name: String) -> Bool { name.hasSuffix("-cue") }

        /// The input level a held capture shows (dBFS).
        static func level(_ name: String) -> Double {
            switch name {
            case "capture-listening-high": -12
            case "capture-no-input", "capture-warming": -100
            default: -42
            }
        }

        // MARK: Inputs

        /// The chords as the default bindings show them.
        private static let chords = DialInputs.Chords(
            dictationKey: "Fn", pauseDictation: "\u{2303}\u{21E7}Space", pasteLast: "\u{2303}\u{2318}V",
            copyLast: "\u{2303}\u{2318}C", recordMeeting: "\u{2325}\u{2318}R", markMoment: "\u{2325}\u{2318}B")
        static let showControlsChord = "\u{2303}\u{21E7}\u{2318}N"
        static let presentingChord = "\u{2303}\u{21E7}\u{2318}H"
        private static let words = "Let's move the review to Thursday and loop in Jon on the pricing draft."
        private static let hallmark = NotchContentState.Hallmark(
            text: "on this Mac \u{00B7} Parakeet Ultra \u{00B7} 0.38 s",
            help: "on this Mac \u{00B7} Parakeet Ultra \u{00B7} S1-mini \u{00B7} 0.38 s")
        private static let microphone = "MacBook Pro Microphone"
        private static let shelfRows = [
            NotchShelfRow(
                id: "r1", time: "1:41 PM", app: "Slack", duration: 12, preview: "Ship notes for the 1.2 build",
                outcome: .inserted),
            NotchShelfRow(
                id: "r2", time: "11:07 AM", app: "Mail", duration: 9, preview: "Can you send the deck to Jon",
                outcome: .inserted),
            NotchShelfRow(
                id: "r3", time: "9:52 AM", app: "Notes", duration: 4, preview: "Remind me to call the dentist",
                outcome: .copied),
        ]

        /// The last dictation, ended 30 s before `now`, so an outcome prefix still shows (D14).
        private static func last(
            _ status: LastDictationInput.Status, destination: String? = "Slack", cleaned: Bool = true
        ) -> LastDictationInput {
            LastDictationInput(
                status: status, cleanedDiffers: cleaned, destination: destination, time: "2:02 PM",
                endedAt: now - 30)
        }

        private static let now: TimeInterval = 800_000_000

        private static func inputs(
            _ layout: DialInputs.Layout = .rest, last: LastDictationInput? = nil, frontmost: String? = "Slack",
            showRecent: Bool = false, rows: Int = 0, hubOpen: Bool = false
        ) -> DialInputs {
            DialInputs(
                layout: layout, lastDictation: last, showRecent: showRecent, shelfRowCount: rows, hubOpen: hubOpen,
                frontmostApp: frontmost, microphone: microphone, chords: chords, now: now)
        }

        // MARK: States

        /// The content for a name, or nil for a name this table does not know. `metrics` are the live screen's
        /// for `-HaloNotchFixture` and this Mac's for snapshots; the `-m0` and full-screen states drop the menu bar.
        static func state(_ name: String, metrics: NotchMetrics) -> NotchContentState? {
            let m0 = name.hasSuffix("-m0") || name == "full-screen-aware"
            let metrics = m0 ? withoutMenuBar(metrics) : metrics
            let reduced = name.hasSuffix("-reduced")
            let base = showsCue(name) ? String(name.dropLast("-cue".count)) : name
            guard var state = content(base, metrics: metrics) else { return nil }
            state.reduceMotion = reduced
            state.lowerEdge = IslandHost.lowerEdge(
                state.shape, metrics: metrics, increaseContrast: false, reduceMotion: reduced)
            // The 9 pt candidate stays reviewable beside the chosen 11 pt token (task 15.2).
            if name == "badges-9" { state.badgeSide = 9 }
            if name == "meeting-settled-contrast" {
                // Increase Contrast: the meeting's forms carry the 1 pt border-hc lower edge (add-notch-meetings D15).
                state.increaseContrast = true
                state.lowerEdge = IslandHost.lowerEdge(
                    state.shape, metrics: metrics, increaseContrast: true, reduceMotion: reduced)
            }
            if name == "membrane-contrast" {
                // Increase Contrast: the swell carries the 1 pt border-hc lower edge (add-notch-membrane M11).
                state.increaseContrast = true
                state.lowerEdge = true
            }
            return state
        }

        /// Full screen or an auto-hiding menu bar: M = 0, so T = H.
        static func withoutMenuBar(_ metrics: NotchMetrics) -> NotchMetrics {
            var metrics = metrics
            metrics.visibleFrame = metrics.frame
            return metrics
        }

        private static func content(_ name: String, metrics: NotchMetrics) -> NotchContentState? {
            func wing(_ kind: FloatingBarKind, fill: CGFloat, streak: Bool = false) -> NotchContentState.Leading {
                .live(FloatingBarModel(kind: kind, fill: fill, showStreak: streak, startedAt: Date()))
            }
            func capture(
                _ leading: NotchContentState.Leading, _ trailing: NotchContentState.Trailing?, hovered: Bool = false
            ) -> NotchContentState {
                NotchContentState(
                    metrics: metrics, shape: .compactCapture(hovered: hovered), leading: leading, trailing: trailing,
                    trailingLifted: hovered)
            }
            let listening = wing(.listening(labeled: false), fill: 0.4)
            let field = NotchContentState.Trailing.symbol("character.cursor.ibeam")
            let pasteable = last(.pasteable(prefix: nil))
            switch name {
            case "aware", "full-screen-aware":
                return NotchContentState(metrics: metrics, shape: .aware(notice: false))
            case "membrane-near", "membrane-close", "membrane-side", "membrane-contrast":
                var membrane = NotchContentState(metrics: metrics, shape: .rest, contentShown: false)
                membrane.membraneOnly = true
                return membrane
            case "aware-p2":
                let h2 = NoticeCatalog.h2()
                return NotchContentState(
                    metrics: metrics, shape: .aware(notice: true), leading: .still(badge: h2.role),
                    trailing: h2.trailing.map(IslandHost.trailing))
            case "capture-warming":
                var warming = capture(wing(.listening(labeled: false), fill: 0), nil)
                warming.warmingSince = CACurrentMediaTime() - HaloTokens.Motion.drawOn
                return warming
            case "capture-listening-low":
                return capture(wing(.listening(labeled: false), fill: 0.25), field)
            case "capture-language":
                return capture(wing(.listening(labeled: false), fill: 0.4), .text("ES"))
            case "capture-listening-high":
                return capture(wing(.listening(labeled: false), fill: 0.8), .text(TimerFormat.dictation(12)))
            case "command-listening":
                var command = capture(wing(.listening(labeled: false), fill: 0.4), .text("Command"))
                command.shape = .compactCapture(hovered: false, command: true)
                return command
            case "capture-no-input":
                return capture(wing(.listening(labeled: false), fill: 0), .symbol("mic.slash"))
            case "capture-paused":
                return capture(wing(.paused(labeled: false), fill: 0.3), .text(TimerFormat.dictation(7)))
            case "capture-writing":
                return capture(
                    wing(.writing(labeled: false), fill: 0.3, streak: true), .text(TimerFormat.dictation(7)))
            case "capture-ready":
                return capture(
                    wing(.ready(labeled: false), fill: FloatingBarMotion.lowerLobeFraction),
                    .text(TimerFormat.latency(0.38)))
            case "capture-hover", "capture-hover-m0", "capture-hover-reduced":
                return capture(listening, field, hovered: true)
            case "notice-compact-info": return notice(NoticeCatalog.l1(count: 1), metrics: metrics)
            case "notice-compact-warning": return notice(NoticeCatalog.h2(), metrics: metrics)
            case "notice-compact-error", "badges-9", "badges-11": return notice(NoticeCatalog.h1(), metrics: metrics)
            case "notice-hover", "notice-hover-m0", "notice-hover-reduced":
                return notice(NoticeCatalog.l1(count: 1), metrics: metrics, hovered: true)
            case "notice-c2": return notice(NoticeCatalog.c2(), metrics: metrics)
            case "notice-d1-word":
                return notice(NoticeCatalog.d1(app: "Microsoft Word"), metrics: metrics, expanded: true)
            case "notice-d5": return notice(NoticeCatalog.d5(app: "Microsoft Word"), metrics: metrics, expanded: true)
            case "notice-m4-wide":
                let m4 = NoticeCatalog.m4(
                    modelID: "parakeet-ultra", modelName: "Parakeet Ultra", neededGB: 2.4, freeGB: 0.8)
                return notice(m4, metrics: metrics, expanded: true)
            case "notice-b1": return notice(NoticeCatalog.b1(), metrics: metrics, expanded: true)
            case "notice-d9": return notice(NoticeCatalog.d9(), metrics: metrics, expanded: true)
            case "notice-d12": return notice(NoticeCatalog.d12(), metrics: metrics, expanded: true)
            case "notice-d13": return notice(NoticeCatalog.d13(app: "Slack"), metrics: metrics, expanded: true)
            case "notice-t1-tip":
                return notice(NoticeCatalog.t1(chord: showControlsChord), metrics: metrics, expanded: true)
            case "dial": return dial(inputs(last: pasteable), metrics: metrics)
            case "dial-caption":
                return dial(inputs(last: pasteable, frontmost: "Safari"), metrics: metrics, hovered: .paste)
            case "dial-short": return dial(inputs(), metrics: metrics)
            case "dial-quick-ask":
                // Ask's Quick Ask control in slot 6 at rest (add-ask D22), with its registered chord.
                var ask = inputs(last: pasteable)
                ask.quickAsk = DialInputs.QuickAsk(chord: "⌃⌘K")
                return dial(ask, metrics: metrics, hovered: .quickAsk)
            case "dial-password": return dial(inputs(last: last(.passwordField)), metrics: metrics)
            case "dial-outcome-d1":
                return dial(
                    inputs(last: last(.pasteable(prefix: DialCatalog.Prefix.copied), destination: "Microsoft Word")),
                    metrics: metrics)
            case "dial-outcome-d2":
                return dial(
                    inputs(last: last(.pasteable(prefix: DialCatalog.Prefix.saved), destination: nil)),
                    metrics: metrics)
            case "dial-outcome-d6":
                return dial(inputs(last: last(.pasteable(prefix: DialCatalog.Prefix.notInserted))), metrics: metrics)
            case "dial-outcome-d10":
                return dial(inputs(last: last(.notTranscribed, destination: nil)), metrics: metrics)
            case "dial-outcome-cancelled":
                return dial(
                    inputs(last: last(.pasteable(prefix: DialCatalog.Prefix.cancelled), destination: nil)),
                    metrics: metrics)
            case "dial-capturing-toggle", "dial-capturing-ptt":
                let layout = DialInputs.Layout.capturing(pushToTalk: name.hasSuffix("-ptt"), paused: false)
                return dial(
                    inputs(layout, last: pasteable), metrics: metrics, shape: .capturingDial, leading: listening,
                    trailing: .text(TimerFormat.dictation(41)), meta: "Listening \u{00B7} into Slack")
            case "dial-writing", "dial-getting-ready":
                return dial(
                    inputs(.writing, last: pasteable), metrics: metrics, shape: .capturingDial,
                    leading: wing(.writing(labeled: false), fill: 0.4, streak: true),
                    trailing: .text(TimerFormat.dictation(41)),
                    meta: name == "dial-writing" ? IslandCaptureCopy.writing : IslandCaptureCopy.gettingReady)
            case "dial-figure-download":
                return dial(
                    inputs(last: pasteable), metrics: metrics,
                    figure: .download(modelName: "Parakeet TDT v2", percent: 62))
            case "dial-figure-p2":
                return dial(inputs(last: pasteable), metrics: metrics, figure: .notice(NoticeCatalog.h2()))
            case "dial-figure-unseen-p1":
                return dial(
                    inputs(last: pasteable), metrics: metrics,
                    figure: .notice(NoticeCatalog.d1(app: "Microsoft Word")))
            case "dial-pinned-focus":
                let dialInputs = inputs(last: pasteable)
                let slots = DialCatalog.slots(for: dialInputs)
                var focus = PinnedFocus(slots: slots)
                focus.move(.right, slots: slots, shelfRows: 0)
                return dial(dialInputs, metrics: metrics, focus: focus.position)
            case "dial-presenting-hint":
                return dial(inputs(), metrics: metrics, metaOverride: .presentingHint(chord: presentingChord))
            case "dial-undone":
                return dial(inputs(last: pasteable), metrics: metrics, metaOverride: .aiEdit(undone: true))
            case "hub-3", "hub-focus-copy", "hub-text-off", "hub-held-rows":
                var rows = shelfRows
                if name == "hub-held-rows" {
                    rows[1].outcome = .held
                    rows[2].outcome = nil
                }
                let focused = name == "hub-focus-copy"
                return hub(
                    rows, metrics: metrics, showWords: name != "hub-text-off", hoveredRow: name == "hub-3" ? "r1" : nil,
                    focusedRow: focused)
            case "hub-2":
                return hub(Array(shelfRows.prefix(2)), metrics: metrics, showWords: true, hoveredRow: nil)
            case "meeting-recording", "meeting-hover-m0":
                return meeting(.recording, shape: .meeting, metrics: metrics)
            case "meeting-recording-reduced":
                // Reduce Motion: the mark is the listening still, as the renderer draws it (D15).
                return meeting(.recording, shape: .meeting, metrics: metrics, reduceMotion: true)
            case "meeting-paused":
                return meeting(.paused, shape: .meeting, metrics: metrics)
            case "meeting-settled", "meeting-settled-contrast":
                return meeting(.recording, shape: .meetingSettled, metrics: metrics)
            case "meeting-settled-paused":
                return meeting(.paused, shape: .meetingSettled, metrics: metrics)
            case "dial-meeting", "dial-meeting-paused", "dial-meeting-pinned", "dial-meeting-captions":
                // The meeting's own dial (add-notch-meetings D8): Pause first, the mark, dot and timer in the wings.
                return meetingDial(
                    paused: name == "dial-meeting-paused", pinned: name == "dial-meeting-pinned",
                    captionsOn: name == "dial-meeting-captions", metrics: metrics)
            case "dial-record", "dial-record-offer":
                // Record Meeting in slot 4 at rest, or the offered call (D9), hovered for its caption.
                var record = inputs(last: pasteable, frontmost: "Safari")
                record.record = DialInputs.Record(offerAppName: name == "dial-record-offer" ? "Zoom" : nil)
                return dial(record, metrics: metrics, hovered: .recordMeeting)
            case "meeting-dictating":
                var dictating = capture(listening, field)
                dictating.shape = .meetingCapture(hovered: false)
                dictating.meetingDot = .recording
                return dictating
            default:
                return nil
            }
        }

        /// A meeting 12 minutes 4 seconds in, as the renderer draws it (add-notch-meetings D1): the full form with the
        /// mark, the dot and the timer, or the settled dot alone. Built by `IslandHost`'s own helpers.
        private static func meeting(
            _ phase: MeetingPresence.Phase, shape: NotchShapeState, metrics: NotchMetrics, reduceMotion: Bool = false
        ) -> NotchContentState {
            let presence = MeetingPresence(phase: phase, elapsedSeconds: 12 * 60 + 4)
            var state = NotchContentState(
                metrics: metrics, shape: shape, accessibilityValue: presence.accessibilityValue ?? "")
            if shape == .meeting {
                state.leading = IslandHost.meetingMark(presence, reduceMotion: reduceMotion)
                state.trailing = .text(presence.timerText)
            }
            state.meetingDot = IslandHost.meetingDot(presence)
            return state
        }

        /// The meeting dial 12 minutes 4 seconds in, as `IslandHost.content` draws it: the short dial with the meeting's
        /// mark and timer in the wings and the dot, the focus ring on Pause when pinned (D8).
        private static func meetingDial(
            paused: Bool, pinned: Bool, captionsOn: Bool, metrics: NotchMetrics
        ) -> NotchContentState {
            let presence = MeetingPresence(phase: paused ? .paused : .recording, elapsedSeconds: 12 * 60 + 4)
            var dialInputs = inputs(
                .meeting(paused: paused), last: last(.pasteable(prefix: nil)), showRecent: true, rows: 3)
            dialInputs.record = DialInputs.Record()
            dialInputs.captionsOn = captionsOn
            let focus = pinned ? PinnedFocus(slots: DialCatalog.slots(for: dialInputs)).position : nil
            var state = dial(
                dialInputs, metrics: metrics, shape: .capturingDial,
                leading: IslandHost.meetingMark(presence, reduceMotion: false) ?? .still(badge: nil),
                trailing: .text(presence.timerText), meta: DialCatalog.meetingMetaRow(paused: paused), focus: focus)
            state.meetingDot = IslandHost.meetingDot(presence)
            state.accessibilityValue = presence.accessibilityValue ?? ""
            return state
        }

        /// A notice as the renderer draws it: compact (with `chevron.down` under the pointer) or expanded.
        private static func notice(
            _ notice: HaloNotice, metrics: NotchMetrics, expanded: Bool = false, hovered: Bool = false
        ) -> NotchContentState {
            let shape: NotchShapeState =
                expanded ? .notice(width: IslandHost.noticeWidth(notice)) : .compactNotice(hovered: hovered)
            return NotchContentState(
                metrics: metrics, shape: shape, leading: .still(badge: notice.role),
                trailing: hovered ? .symbol("chevron.down") : notice.trailing.map(IslandHost.trailing),
                body: expanded ? .notice(notice) : .none, accessibilityValue: notice.title)
        }

        /// The dial at rest (S10 with words when they may be shown, else S11), the capturing dial or the writing
        /// dial, with the renderer's meta row.
        private static func dial(
            _ inputs: DialInputs, metrics: NotchMetrics, shape: NotchShapeState? = nil,
            leading: NotchContentState.Leading = .still(badge: nil), trailing: NotchContentState.Trailing? = nil,
            meta: String? = nil, metaOverride: NotchContentState.Meta? = nil, figure: StatusFigure? = nil,
            hovered: DialControlID? = nil, focus: PinnedFocus.Position? = nil
        ) -> NotchContentState {
            let text = shape == nil && inputs.lastDictation?.mayBePasted == true ? words : nil
            let shape = shape ?? .dial(withText: text != nil)
            let body = NotchContentState.Dial(
                slots: DialCatalog.slots(for: inputs),
                meta: metaOverride ?? .text(meta ?? DialCatalog.metaRow(for: inputs)), text: text,
                hallmark: text == nil ? nil : hallmark, statusFigure: figure)
            return NotchContentState(
                metrics: metrics, shape: shape, leading: leading, trailing: trailing, body: .dial(body),
                hoveredControl: hovered, focus: focus)
        }

        /// The hub (S13): Recent pressed and `rows.count` shelf rows under the dial.
        private static func hub(
            _ rows: [NotchShelfRow], metrics: NotchMetrics, showWords: Bool, hoveredRow: String?,
            focusedRow: Bool = false
        ) -> NotchContentState {
            let dialInputs = inputs(
                last: last(.pasteable(prefix: nil)), showRecent: true, rows: rows.count, hubOpen: true)
            let count = min(rows.count, NotchLayout.shelfRows(metrics: metrics))
            let shelf = NotchShelf.items(
                rows: rows, lastDictationID: nil, limit: count, showWords: showWords, hovered: hoveredRow,
                focused: focusedRow ? rows.first?.id : nil)
            let text = showWords ? words : nil
            let body = NotchContentState.Dial(
                slots: DialCatalog.slots(for: dialInputs), meta: .text(DialCatalog.metaRow(for: dialInputs)),
                text: text, hallmark: text == nil ? nil : hallmark, shelf: shelf)
            return NotchContentState(
                metrics: metrics, shape: .hub(rows: count, withText: text != nil), leading: .still(badge: nil),
                body: .dial(body),
                hoveredRow: hoveredRow, focus: focusedRow ? .shelfRow(0) : nil)
        }

        // MARK: Snapshot windows

        /// One snapshot window: a non-activating panel that can be captured (`.readOnly`, so the log line reads
        /// `key=panel`), holding the backdrop and the production content. The badge entries stack one scene per
        /// role so the three badges compare side by side in one PNG.
        static func window(_ name: String) -> NSWindow {
            let metrics = NotchMetrics.thisMac
            var states: [NotchContentState] = []
            if name.hasPrefix("badges-"), let base = state(name, metrics: metrics) {
                for notice in [NoticeCatalog.l1(count: 1), NoticeCatalog.h2(), NoticeCatalog.h1()] {
                    var scene = base
                    scene.leading = .still(badge: notice.role)
                    scene.trailing = notice.trailing.map(IslandHost.trailing)
                    states.append(scene)
                }
            } else if let state = state(name, metrics: metrics) {
                states = [state]
            }
            let size = IslandPanelSpec.panelSize(metrics: metrics)
            let sceneHeight = states.count > 1 ? metrics.t + HaloTokens.Island.wingNotice : size.height
            let frame = CGRect(x: 0, y: 0, width: size.width, height: sceneHeight * CGFloat(max(states.count, 1)))
            let panel = NSPanel(
                contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.sharingType = .readOnly
            panel.hasShadow = false
            let root = FlippedView(frame: frame)
            for (index, state) in states.enumerated() {
                let scene = NotchFixtureScene(
                    state: state, target: target(name, state: state), height: sceneHeight, level: level(name),
                    cue: showsCue(name), pointer: membranePointer(name, metrics: metrics))
                scene.frame.origin.y = sceneHeight * CGFloat(index)
                root.addSubview(scene)
            }
            panel.contentView = root
            return panel
        }
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    /// The membrane snapshots' pointer: a neutral arrow (hull fill, white keyline) with its hot spot at the origin.
    private final class FixturePointerGlyph: NSView {
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            let arrow = NSBezierPath()
            arrow.move(to: CGPoint(x: 1, y: 1))
            for point in [(1, 17.5), (5.2, 13.6), (8, 20), (10.6, 18.9), (7.9, 12.6), (13.6, 12.6)] {
                arrow.line(to: CGPoint(x: point.0, y: point.1))
            }
            arrow.close()
            arrow.lineJoinStyle = .round
            arrow.lineWidth = 1.2
            HaloTokens.Color.islandHull.nsColor.setFill()
            arrow.fill()
            NSColor.white.setStroke()
            arrow.stroke()
        }
    }

    /// One notch over a menu bar backdrop: the wallpaper (white in light, the Lydite ground in dark), the 34 pt
    /// menu bar strip with three status items from x +141.5 (or, at M = 0, the black band of a full-screen app),
    /// the housing, and over them the production `NotchPanelContent` placed at the panel's origin, so the shape
    /// sits on the housing by `NotchHullLayer.transform` exactly as on screen.
    private final class NotchFixtureScene: NSView {
        private let metrics: NotchMetrics

        init(
            state: NotchContentState, target: NotchShape, height: CGFloat, level: Double, cue: Bool = false,
            pointer: CGPoint? = nil
        ) {
            metrics = state.metrics
            let size = IslandPanelSpec.panelSize(metrics: metrics)
            super.init(frame: CGRect(x: 0, y: 0, width: size.width, height: height))
            wantsLayer = true
            layer?.masksToBounds = true
            let content = NotchPanelContent(metrics: metrics, level: { level }, actions: NotchContentActions())
            addSubview(content)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.show(state, target: target, spring: nil, at: CACurrentMediaTime())
            if cue { content.hull.showCueStill(highContrast: state.increaseContrast) }
            CATransaction.commit()
            if let pointer {
                // Fixture only: where the membrane's sample was, so the review can see the swell follow it.
                let glyph = FixturePointerGlyph(frame: CGRect(x: 0, y: 0, width: 16, height: 22))
                glyph.frame.origin = CGPoint(x: size.width / 2 + pointer.x, y: pointer.y)
                addSubview(glyph)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var isFlipped: Bool { true }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            (dark ? HaloTokens.Color.ground.nsColor : NSColor.white).setFill()
            bounds.fill()
            let center = bounds.width / 2
            if metrics.m > 0 {
                HaloTokens.Color.sunken.nsColor.withAlphaComponent(0.6).setFill()
                CGRect(x: 0, y: 0, width: bounds.width, height: metrics.m).fill()
                HaloTokens.Color.ink3.nsColor.setFill()
                for index in 0..<3 {
                    let x = center + 141.5 + CGFloat(index) * 48
                    NSBezierPath(
                        roundedRect: CGRect(x: x, y: (metrics.m - 14) / 2, width: 24, height: 14), xRadius: 3,
                        yRadius: 3
                    ).fill()
                }
            } else {
                HaloTokens.Color.islandHull.nsColor.setFill()
                CGRect(x: 0, y: 0, width: bounds.width, height: metrics.h).fill()
            }
            HaloTokens.Color.islandHull.nsColor.setFill()
            CGRect(x: center - metrics.n / 2, y: 0, width: metrics.n, height: metrics.h).fill()
        }
    }
#endif
