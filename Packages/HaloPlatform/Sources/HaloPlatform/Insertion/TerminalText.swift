import Foundation

/// The text pasted into a terminal (add-dictation design.md D8 "Terminals"). Halo cannot see
/// whether the shell enabled bracketed paste, so a line break could run a command: trailing
/// breaks are removed and inner breaks, with the spaces around them, become single spaces.
public enum TerminalText {
    /// Pure: "ls\nla\n" gives "ls la"; `\r\n` and `\r` count as one break; no trailing space.
    public static func shape(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
