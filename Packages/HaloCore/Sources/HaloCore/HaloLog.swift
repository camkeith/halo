import os

/// Unified-logging identity shared by the app and its services (design.md D6).
public enum HaloLog {
    /// A constant, not the bundle id, so one predicate covers app, services, Debug and Release.
    public static let subsystem = "io.github.camkeith.halo"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let xpc = Logger(subsystem: subsystem, category: "xpc")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
    public static let speech = Logger(subsystem: subsystem, category: "speech")
    public static let llm = Logger(subsystem: subsystem, category: "llm")
    public static let models = Logger(subsystem: subsystem, category: "models")
    public static let store = Logger(subsystem: subsystem, category: "store")
    /// The Calendar section (add-calendar-views D22); every line comes from `CalendarLogLine`.
    public static let calendar = Logger(subsystem: subsystem, category: "calendar")
    /// Notes editor and index (add-notes-editor D24): codes, counts and durations only, never note text.
    public static let notes = Logger(subsystem: subsystem, category: "notes")

    /// Latency intervals (`prewarm`, `finalPass`, `modelLoad`, `endOfSpeechToText`), add-speech-service D9;
    /// `captureClose` (finishing a capture through the key release), add-capture-hub; `meetingLiveHop` (one live
    /// meeting window's decode) and `meetingRepassBlock` (one post-meeting block), add-meeting-capture D8 and D11, never
    /// inside `endOfSpeechToText`.
    public static let signposter = OSSignposter(subsystem: subsystem, category: "latency")
}
