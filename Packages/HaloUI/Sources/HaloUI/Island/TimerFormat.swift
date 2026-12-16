import Foundation

/// Wing timer and latency figure formatters (design.md 6.1, T29).
public enum TimerFormat {
    /// Dictation wing `mm:ss` (zero-padded minutes), then `h:mm:ss` from an hour (it fits the capturing wing).
    public static func dictation(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3_600 { return meeting(s) }
        let m = s / 60
        let r = s % 60
        return String(format: "%02d:%02d", m, r)
    }

    /// Meeting wing `h:mm:ss`.
    public static func meeting(_ seconds: Int) -> String {
        let s = max(0, seconds)
        let h = s / 3600
        let m = (s % 3600) / 60
        let r = s % 60
        return String(format: "%d:%02d:%02d", h, m, r)
    }

    /// Struck latency figure: `0.38 s` under 10 s, `12.4 s` under 100 s, else `m:ss`.
    public static func latency(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 10 {
            return String(format: "%.2f s", s)
        }
        if s < 100 {
            return String(format: "%.1f s", s)
        }
        let total = Int(s.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
