import Foundation
import HaloCore

/// The text pasted into a terminal (add-dictation design.md D8 "Terminals"). Halo cannot see
/// whether the shell enabled bracketed paste, so a line break could run a command: trailing
/// breaks are removed and inner breaks, with the spaces around them, become single spaces. A tab
/// becomes a space and every other control character is removed, so a snippet or `{clipboard}`
/// text cannot send Ctrl-O or end a bracketed paste (add-personalization D14).
public enum TerminalText {
    /// Pure: "ls\nla\n" gives "ls la"; `\r\n` and `\r` count as one break; no trailing space.
    public static func shape(_ text: String) -> String {
        var plain = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\t" {
                plain.append(" ")
            } else if !SnippetFold.isControl(scalar) || scalar == "\n" || scalar == "\r" {
                plain.append(scalar)
            }
        }
        return String(plain).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
