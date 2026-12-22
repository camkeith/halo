import SwiftUI

/// One key as Halo draws it (add-onboarding-shortcuts D11): the word printed on a Mac key in Martian Mono, and the
/// name VoiceOver reads. Words, never the ⌃⌥⌘⇧ symbols, because the bundled Martian Mono has no glyph for them.
/// A `count` cap is the `×2` that follows a double-tapped key; it is drawn as a mark, not a key.
public struct KeyCap: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case key, count }

    public let label: String
    public let accessibilityName: String
    public let kind: Kind

    public init(_ label: String, accessibilityName: String, kind: Kind = .key) {
        self.label = label
        self.accessibilityName = accessibilityName
        self.kind = kind
    }

    public static let fn = KeyCap("fn", accessibilityName: "Fn")
    public static let control = KeyCap("control", accessibilityName: "Control")
    public static let option = KeyCap("option", accessibilityName: "Option")
    public static let shift = KeyCap("shift", accessibilityName: "Shift")
    public static let command = KeyCap("command", accessibilityName: "Command")
    public static let rightOption = KeyCap("right option", accessibilityName: "Right Option")
    public static let rightCommand = KeyCap("right command", accessibilityName: "Right Command")
    public static let space = KeyCap("space", accessibilityName: "Space")
    public static let escape = KeyCap("esc", accessibilityName: "Escape")
    /// Follows a key pressed twice; VoiceOver reads "<Key>, twice".
    public static let twiceMark = KeyCap("×2", accessibilityName: "twice", kind: .count)

    /// The keys that are not characters, as AppKit's key equivalents spell them.
    private static let named: [String: KeyCap] = {
        var caps: [String: KeyCap] = [
            KeyChord.space: .space,
            KeyChord.escape: .escape,
            KeyChord.returnKey: KeyCap("return", accessibilityName: "Return"),
            KeyChord.deleteKey: KeyCap("delete", accessibilityName: "Delete"),
            KeyChord.upArrow: KeyCap("up", accessibilityName: "Up Arrow"),
            KeyChord.downArrow: KeyCap("down", accessibilityName: "Down Arrow"),
            KeyChord.leftArrow: KeyCap("left", accessibilityName: "Left Arrow"),
            KeyChord.rightArrow: KeyCap("right", accessibilityName: "Right Arrow"),
            "\t": KeyCap("tab", accessibilityName: "Tab"),
            "\u{F728}": KeyCap("del", accessibilityName: "Forward Delete"),
            "\u{F729}": KeyCap("home", accessibilityName: "Home"),
            "\u{F72B}": KeyCap("end", accessibilityName: "End"),
            "\u{F72C}": KeyCap("page up", accessibilityName: "Page Up"),
            "\u{F72D}": KeyCap("page down", accessibilityName: "Page Down"),
        ]
        // NSF1FunctionKey (U+F704) to NSF20FunctionKey.
        for number in 1...20 {
            guard let scalar = Unicode.Scalar(0xF703 + number) else { continue }
            caps[String(Character(scalar))] = KeyCap("F\(number)", accessibilityName: "F\(number)")
        }
        return caps
    }()

    /// A chord's caps: modifiers in the order control, option, shift, command, then the key's word.
    public static func caps(for chord: KeyChord) -> [KeyCap] {
        var caps: [KeyCap] = []
        if chord.modifiers.contains(.control) { caps.append(.control) }
        if chord.modifiers.contains(.option) { caps.append(.option) }
        if chord.modifiers.contains(.shift) { caps.append(.shift) }
        if chord.modifiers.contains(.command) { caps.append(.command) }
        if let named = named[chord.key] {
            caps.append(named)
        } else {
            let character = chord.key.uppercased()
            caps.append(KeyCap(character, accessibilityName: character))
        }
        return caps
    }

    /// The caps held to dictate with `key`.
    public static func hold(key: DictationSettingsViewState.Key) -> [KeyCap] {
        switch key {
        case .fn: [.fn]
        case .rightOption: [.rightOption]
        case .rightCommand: [.rightCommand]
        case .controlOption: [.control, .option]
        }
    }

    /// The caps held to give a voice command with `key` (add-voice-commands D13).
    static func command(key: DictationSettingsViewState.Key) -> [KeyCap] {
        hold(key: key) + [key == .controlOption ? .command : .control]
    }

    /// The key pressed twice: its caps, then `×2` (never two identical caps, which read as a chord).
    public static func twice(key: DictationSettingsViewState.Key) -> [KeyCap] {
        hold(key: key) + [.twiceMark]
    }

    /// What VoiceOver reads for a group: the names joined, "Control, Shift, Space" or "Right Option, twice".
    public static func accessibilityLabel(_ caps: [KeyCap]) -> String {
        caps.map(\.accessibilityName).joined(separator: ", ")
    }
}

/// One key cap (D11): `sunken` fill, 1 pt `border` stroke, radius `sm`, at least 24 by 22 pt, the word in Martian
/// Mono 12 pt `ink`. Down, it fills `graphite` with an `onGraphite` word and settles with the snap spring; under
/// Reduce Motion the change is a 120 ms fade. Never gold.
public struct KeyCapView: View {
    private let cap: KeyCap
    private let isDown: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ cap: KeyCap, isDown: Bool = false) {
        self.cap = cap
        self.isDown = isDown
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: HaloTokens.Radius.sm, style: .continuous)
    }

    public var body: some View {
        switch cap.kind {
        case .count:
            Text(cap.label)
                .haloTextStyle(HaloTokens.Typography.monoCode)
                .foregroundStyle(HaloTokens.Color.ink2.color)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(cap.accessibilityName)
        case .key:
            Text(cap.label)
                .haloTextStyle(HaloTokens.Typography.monoCode)
                .foregroundStyle((isDown ? HaloTokens.Color.onGraphite : HaloTokens.Color.ink).color)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, HaloTokens.Spacing.xs + HaloTokens.Spacing.xxs)
                .frame(minWidth: 24, minHeight: 22)
                .background {
                    shape.fill(HaloTokens.Color.sunken.color)
                        .overlay { shape.fill(HaloTokens.Color.graphite.color).opacity(isDown ? 1 : 0) }
                }
                .overlay { shape.strokeBorder(HaloTokens.Color.border.color, lineWidth: 1) }
                // A cap never gives up its padding to a tight row.
                .fixedSize()
                .animation(
                    reduceMotion
                        ? .easeInOut(duration: HaloTokens.Motion.reduceMotionFade)
                        : .snappy(duration: HaloTokens.Motion.snap),
                    value: isDown
                )
                .accessibilityLabel(cap.accessibilityName)
        }
    }
}

/// Caps pressed together (or a key and its `×2`), read by VoiceOver as one element with the names joined.
public struct KeyCapGroup: View {
    private let caps: [KeyCap]
    private let isDown: Bool

    public init(_ caps: [KeyCap], isDown: Bool = false) {
        self.caps = caps
        self.isDown = isDown
    }

    public var body: some View {
        HStack(spacing: HaloTokens.Spacing.xs) {
            ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                KeyCapView(cap, isDown: isDown)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(KeyCap.accessibilityLabel(caps))
    }
}
