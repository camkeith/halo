import AppKit
import ApplicationServices
import HaloCore
import HaloPlatform
import HaloUI
import Testing

@testable import Halo

/// The panel's accessibility tree (improve-notch-island task 12.5, report 17 §6.1): states made by the production
/// renderer over fakes, drawn by the production panel content in a window placed out of sight, and read through the
/// AX API on this process as VoiceOver reads it. That needs the Accessibility grant the development host already
/// holds for dictation; without it (a CI runner) the suite is skipped, never requested. One group "Halo" whose value is the state, a notice
/// as one group, every button's label equal to its help tag, the shelf rows' "Copy" action, and the dictation's
/// full words in its label when the visible text is cut.
@Suite(.enabled(if: AXIsProcessTrusted()), .serialized) @MainActor struct NotchAccessibilityTests {
    struct Node {
        var role: String
        var label: String
        var value: String
        var help: String
        var actions: [String]
        var depth: Int
    }

    private let windows = WindowKeeper()
    private static let session = UUID()
    private static let longWords =
        "Send the revised pricing deck to Priya before the review on Thursday, and copy Marco on the thread so he "
        + "can check the numbers for the second quarter against the forecast."

    // MARK: Fixtures

    /// A toggle dictation into Slack: the compact wings.
    private func listening() -> NotchRig {
        let rig = NotchRig()
        rig.host.hotkey(modelCold: false, microphoneReady: true, appName: "Slack")
        rig.update {
            $0.state = .listening(.toggle, sessionID: Self.session)
            $0.focus = HotkeyFocusSnapshot(hasTextField: true, appName: "Slack", isSecure: false)
            $0.holdToTalk = false
        }
        return rig
    }

    private func committed(_ rig: NotchRig) throws -> NotchContentState {
        try #require(rig.canvas.commits.last?.content, "nothing committed")
    }

    /// Draws `state` through the production content in a window out of sight and reads its tree through the AX
    /// API, as VoiceOver does: SwiftUI builds its accessibility nodes only for a connected assistive client.
    private func tree(_ state: NotchContentState) async -> [Node] {
        let content = NotchPanelContent(metrics: state.metrics, level: { -42 }, actions: NotchContentActions())
        let window = CARenderedView.offscreenWindow(for: content)
        windows.append(window)
        let identifier = "notch-accessibility-\(UUID().uuidString)"
        window.setAccessibilityIdentifier(identifier)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.show(
            state, target: NotchLayout.target(state.shape, metrics: state.metrics), spring: nil,
            at: CACurrentMediaTime())
        CATransaction.commit()
        // Far below every screen, so nothing shows; the AX tree lists only ordered-in windows.
        window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try? await Task.sleep(for: .milliseconds(500))
        // The first read connects the client and builds the tree; the second reads it filled in.
        _ = Self.read(identifier)
        try? await Task.sleep(for: .milliseconds(400))
        let nodes = Self.read(identifier)
        if nodes.isEmpty { AXTree.reportEmptyTree(for: window, identifier: identifier) }
        return nodes
    }

    private static func read(_ identifier: String) -> [Node] {
        let app = AXUIElementCreateApplication(getpid())
        guard let window = children(app).first(where: { string($0, kAXIdentifierAttribute) == identifier }) else {
            return []
        }
        var nodes: [Node] = []
        for child in children(window) { walk(child, depth: 0, into: &nodes) }
        return nodes
    }

    private static func walk(_ element: AXUIElement, depth: Int, into nodes: inout [Node]) {
        guard depth < 30 else { return }
        var names: CFArray?
        _ = AXUIElementCopyActionNames(element, &names)
        // A custom action reads "Name:Copy\nTarget:...\nSelector:...".
        let actions = ((names as? [String]) ?? []).compactMap { name -> String? in
            guard name.hasPrefix("Name:") else { return nil }
            return name.dropFirst(5).split(separator: "\n").first.map(String.init)
        }
        nodes.append(
            Node(
                role: string(element, kAXRoleAttribute) ?? "",
                label: string(element, kAXDescriptionAttribute) ?? "",
                value: string(element, kAXValueAttribute) ?? "",
                help: string(element, kAXHelpAttribute) ?? "",
                actions: actions, depth: depth))
        for child in children(element) { walk(child, depth: depth + 1, into: &nodes) }
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        AXUIElementSetMessagingTimeout(element, 2)
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
            let array = value as? [AnyObject]
        else { return [] }
        return array.map { $0 as! AXUIElement }
    }

    private static func summary(_ nodes: [Node]) -> String {
        nodes.map { "\(String(repeating: " ", count: $0.depth))\($0.role)[\($0.label)|\($0.value)|\($0.help)]" }
            .joined(separator: "\n")
    }

    /// The root group: "Halo", with the state as its value.
    private func expectHaloGroup(_ nodes: [Node], value: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let root = nodes.first { $0.label == "Halo" }
        #expect(root != nil, "no Halo group:\n\(Self.summary(nodes))", sourceLocation: sourceLocation)
        #expect(root?.role == NSAccessibility.Role.group.rawValue, sourceLocation: sourceLocation)
        #expect(root?.value == value, sourceLocation: sourceLocation)
    }

    /// Every button's VoiceOver label is its help tag (report 17 §4.1).
    private func expectButtonsLabeledAsHelp(_ nodes: [Node], sourceLocation: SourceLocation = #_sourceLocation) {
        let buttons = nodes.filter { $0.role == NSAccessibility.Role.button.rawValue && !$0.help.isEmpty }
        #expect(!buttons.isEmpty, "no buttons:\n\(Self.summary(nodes))", sourceLocation: sourceLocation)
        for button in buttons {
            #expect(button.label == button.help, "\(button.label) vs \(button.help)", sourceLocation: sourceLocation)
        }
        let unlabeled = nodes.filter { $0.role == NSAccessibility.Role.button.rawValue && $0.label.isEmpty }
        #expect(unlabeled.isEmpty, "unlabeled buttons:\n\(Self.summary(nodes))", sourceLocation: sourceLocation)
    }

    // MARK: Tests

    @Test func listeningReadsTheStateAndTheDestination() async throws {
        let rig = listening()
        let state = try committed(rig)
        guard case .compactCapture = state.shape else {
            Issue.record("listening drew \(state.shape)")
            return
        }
        #expect(state.accessibilityValue == "Listening, into Slack")
        expectHaloGroup(await tree(state), value: "Listening, into Slack")
    }

    @Test func theCapturingDialKeepsTheValueAndLabelsEveryButtonAsItsHelpTag() async throws {
        let rig = listening()
        rig.host.showControls()
        let state = try committed(rig)
        guard case .dial = state.body else {
            Issue.record("no dial: \(state.shape)")
            return
        }
        let nodes = await tree(state)
        expectHaloGroup(nodes, value: "Listening, into Slack")
        expectButtonsLabeledAsHelp(nodes)
        // A disabled control carries its reason as its label.
        let microphone = nodes.first { $0.label == "Change the microphone after this dictation" }
        #expect(microphone?.role == NSAccessibility.Role.button.rawValue, "\(Self.summary(nodes))")
    }

    @Test func aNoticeIsOneGroupWithItsActionAsAButton() async throws {
        let rig = NotchRig()
        let b1 = NoticeCatalog.b1()
        rig.host.post(b1)
        let state = try committed(rig)
        guard case .notice = state.body else {
            Issue.record("B1 drew \(state.shape)")
            return
        }
        let nodes = await tree(state)
        expectHaloGroup(nodes, value: b1.title)
        let group = try #require(
            nodes.first { $0.role == NSAccessibility.Role.group.rawValue && $0.label == b1.title && $0.depth > 0 },
            "no notice group:\n\(Self.summary(nodes))")
        let inside = nodes.drop { !($0.label == group.label && $0.depth == group.depth) }.dropFirst()
            .prefix { $0.depth > group.depth }
        let texts = inside.map { "\($0.label) \($0.value)" }.joined(separator: " ")
        #expect(texts.contains(b1.title), "\(Self.summary(nodes))")
        if let detail = b1.detail { #expect(texts.contains(detail), "\(Self.summary(nodes))") }
        let buttons = inside.filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.label)
        if let action = b1.action { #expect(buttons.contains(action.verb), "\(buttons)") }
        #expect(buttons.contains("Close"), "\(buttons)")
        expectButtonsLabeledAsHelp(nodes)
    }

    @Test func theDialsWordsCarryTheFullTextWhenTheVisibleTextIsCut() async throws {
        let tools = NotchToolsRig()
        tools.last = LastTranscript(text: Self.longWords, language: .en, time: Date(), cancelled: false)
        tools.sync()
        tools.rig.update {
            $0.lastOutcome = .inserted(.verified)
            $0.lastOutcomeDate = Date()
        }
        _ = try #require(tools.openDial())
        let state = try committed(tools.rig)
        guard case .dial(let dial) = state.body, let words = dial.text else {
            Issue.record("the dial shows no words: \(state.body)")
            return
        }
        let visible = WordCut.cut(words, lines: 2, width: state.column.width, measure: NotchShelf.measure)
        #expect(visible != words, "the fixture is not long enough to be cut")
        let nodes = await tree(state)
        // SwiftUI exposes a text's label as its value; the help tag holds the same full words.
        let full = nodes.first { $0.label == Self.longWords || $0.value == Self.longWords }
        #expect(full != nil, "\(Self.summary(nodes))")
        #expect(full?.help == Self.longWords)
        expectButtonsLabeledAsHelp(nodes)
    }

    @Test func hubRowsReadTheirTimeAndAppAndOfferCopy() async throws {
        let rig = NotchRig()
        rig.update {
            $0.settings.showRecentDictations = true
            $0.historyOn = true
        }
        rig.host.setShelf([
            NotchShelfRow(
                id: "earlier", time: "13:41", app: "Slack", duration: 4, preview: "See you at three.",
                outcome: .inserted),
            NotchShelfRow(
                id: "before", time: "13:12", app: "Mail", duration: 9, preview: "Thanks for the notes.",
                outcome: .inserted),
        ])
        rig.host.showControls()
        rig.host.showControls()
        let state = try committed(rig)
        guard case .hub = state.shape else {
            Issue.record("no hub: \(state.shape)")
            return
        }
        let nodes = await tree(state)
        let row = try #require(
            nodes.first { $0.label.hasPrefix("Dictation from 13:41 in Slack") }, "\(Self.summary(nodes))")
        #expect(row.label == "Dictation from 13:41 in Slack: See you at three.")
        #expect(row.actions.contains("Copy"), "\(row.actions)")
        expectButtonsLabeledAsHelp(nodes)

        // Words only while "Show last dictation in the notch" is on.
        rig.update { $0.settings.showLastDictation = false }
        let quiet = await tree(try committed(rig))
        let plain = try #require(quiet.first { $0.label.hasPrefix("Dictation from 13:41") }, "\(Self.summary(quiet))")
        #expect(plain.label == "Dictation from 13:41 in Slack")
        #expect(plain.actions.contains("Copy"))
    }
}

/// The condensed hallmark fits the dial's 296 pt column for every engine Halo can name (task 12.5).
@MainActor @Suite struct HostedHallmarkFitTests {
    @Test func everyEngineNameFitsTheCondensedHallmark() throws {
        try HaloFonts.registerBundledFonts()
        for engine in SpeechEngineID.allCases {
            let text = "on this Mac \u{00B7} \(engine.displayName) \u{00B7} 12.40 s"
            let width = HallmarkView.width(text: text, style: .condensed)
            #expect(width <= NotchLayout.contentWidth, "\(engine.displayName): \(width) pt")
        }
    }
}
