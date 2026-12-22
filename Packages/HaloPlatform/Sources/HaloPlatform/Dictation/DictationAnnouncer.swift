import AppKit
import Foundation
import HaloCore

/// "Announce when listening starts" (improve-notch-island D18, O18). Stored under `notices.announceListening`.
public enum AnnounceListening: String, Sendable, CaseIterable {
    /// Speak "Listening" on headphones; on speakers play a tone while VoiceOver runs (the default).
    case headphonesElseTone
    /// Speak "Listening" on any output.
    case always
    /// Play the tone while VoiceOver runs, never speak.
    case tone
    /// Neither.
    case never
}

/// The one poster of capture announcements (improve-notch-island D18), whichever surface draws the dictation:
/// "Listening" by output route ("Listening, Spanish" with more than one language), "No microphone input from <device>", "Dictation paused", "Writing" only past 1 s,
/// "Inserted into <app>" and "Dictation cancelled". The capture hub has no echo cancellation, so on speakers the
/// start cue is a tone instead of speech, and only while VoiceOver runs; without VoiceOver Halo stays silent. At
/// key-down, an announcement Halo posted in the last 3 s is interrupted. The output route is the cached one; the
/// key-down path reads no CoreAudio property.
@MainActor public final class DictationAnnouncer {
    public struct Announcement: Sendable, Equatable {
        public enum Priority: Sendable, Equatable {
            case high, medium
        }

        public var text: String
        public var priority: Priority

        public init(_ text: String, priority: Priority) {
            self.text = text
            self.priority = priority
        }
    }

    /// The start cue chosen at key-down.
    enum Cue: Equatable {
        case speak, tone, none
    }

    /// An announcement this recent is interrupted at the next key-down; also how long after Ready or Resume a
    /// dictation counts as likely.
    public static let interruptWindow: Duration = .seconds(3)
    /// "Writing" is spoken only if processing lasts this long.
    public static let writingDelay: Duration = .seconds(1)
    /// The interrupting announcement: a single space at high priority.
    public static let interruption = Announcement(" ", priority: .high)

    /// D18's fallback: hold medium announcements while a dictation is likely (within 3 s of Ready or Resume).
    /// Off until the on-device VoiceOver check (task 17.10) shows the interruption does not silence VoiceOver.
    public var defersWhileDictationLikely = false

    private let postAnnouncement: @MainActor (Announcement) -> Void
    private let playTone: @MainActor () -> Void
    private let isVoiceOverEnabled: @MainActor () -> Bool
    private let isHeadphones: @Sendable () -> Bool
    private let setting: @MainActor () -> AnnounceListening
    private let clock: any InsertionClock
    private let shownLanguage: @MainActor () -> DictationLanguage?

    /// The language of the dictation that started last, nil while the owner dictates in one language. Read once at
    /// key-down, in the same turn as the session's own, so what the bar and the notch show is what the session uses
    /// even after the focus moves (add-writing-styles-and-languages D7).
    public private(set) var language: DictationLanguage?

    private var state = DictationState.idle
    private var cue: Cue?
    private var lastPost: Duration?
    private var likelyUntil: Duration?
    private var writingTask: Task<Void, Never>?
    private var held: [Announcement] = []
    private var flushTask: Task<Void, Never>?

    /// - Parameters:
    ///   - isHeadphones: the cached route (`OutputRouteCache.isHeadphones`), never a CoreAudio read.
    ///   - language: the language a dictation started now uses, nil when there is only one (D7).
    public init(
        post: @escaping @MainActor (Announcement) -> Void,
        playTone: @escaping @MainActor () -> Void,
        isVoiceOverEnabled: @escaping @MainActor () -> Bool,
        isHeadphones: @escaping @Sendable () -> Bool,
        setting: @escaping @MainActor () -> AnnounceListening,
        language: @escaping @MainActor () -> DictationLanguage? = { nil },
        clock: any InsertionClock
    ) {
        shownLanguage = language
        postAnnouncement = post
        self.playTone = playTone
        self.isVoiceOverEnabled = isVoiceOverEnabled
        self.isHeadphones = isHeadphones
        self.setting = setting
        self.clock = clock
    }

    /// The live announcer: `NSAccessibility` announcements, the system sound "Tink", `isVoiceOverEnabled`, the
    /// route's cache and the setting.
    public static func live(route: OutputRouteCache, settings: DictationSettings, clock: any InsertionClock)
        -> DictationAnnouncer
    {
        DictationAnnouncer(
            post: { announcement in
                let priority: NSAccessibilityPriorityLevel = announcement.priority == .high ? .high : .medium
                NSAccessibility.post(
                    element: NSApplication.shared, notification: .announcementRequested,
                    userInfo: [.announcement: announcement.text, .priority: priority.rawValue])
            },
            playTone: { NSSound(named: "Tink")?.play() },
            isVoiceOverEnabled: { NSWorkspace.shared.isVoiceOverEnabled },
            isHeadphones: { route.isHeadphones },
            setting: { [weak settings] in settings?.announceListening ?? .headphonesElseTone },
            language: { [weak settings] in settings?.shownLanguage },
            clock: clock)
    }

    /// Posts nothing and plays nothing (harnesses).
    public static func silent(clock: any InsertionClock) -> DictationAnnouncer {
        DictationAnnouncer(
            post: { _ in }, playTone: {}, isVoiceOverEnabled: { false }, isHeadphones: { false }, setting: { .never },
            clock: clock)
    }

    static func cue(for setting: AnnounceListening, headphones: Bool) -> Cue {
        switch setting {
        case .headphonesElseTone: headphones ? .speak : .tone
        case .always: .speak
        case .tone: .tone
        case .never: .none
        }
    }

    // MARK: Events

    /// A dictation session's key-down: interrupts recent speech, chooses the start cue and plays the tone.
    public func keyDown() {
        language = shownLanguage()
        if let lastPost, clock.now - lastPost < Self.interruptWindow {
            postAnnouncement(Self.interruption)
            self.lastPost = nil
        }
        let chosen = Self.cue(for: setting(), headphones: isHeadphones())
        cue = chosen
        if chosen == .tone, isVoiceOverEnabled() { playTone() }
    }

    /// Every change of the controller's state.
    public func stateChanged(from previous: DictationState, to next: DictationState) {
        state = next
        if case .finalizing = next {
            if writingTask == nil { scheduleWriting() }
        } else {
            writingTask?.cancel()
            writingTask = nil
        }
        switch next {
        case .listening:
            if case .listening = previous { return }
            if case .paused = previous { likelyUntil = clock.now + Self.interruptWindow }
            if (cue ?? Self.cue(for: setting(), headphones: isHeadphones())) == .speak {
                let spoken = language.map { "Listening, \($0.displayName())" } ?? "Listening"
                emit(Announcement(spoken, priority: .high))
            }
        case .paused:
            if case .paused = previous { return }
            emit(Announcement("Dictation paused", priority: .medium))
        case .inserted(_, let appName):
            likelyUntil = clock.now + Self.interruptWindow
            emit(Announcement(appName.map { "Inserted into \($0)" } ?? "Inserted", priority: .medium))
        case .idle, .finalizing, .failed:
            break
        }
    }

    /// The session ended by cancel (Esc or Cancel Dictation).
    public func cancelled() {
        emit(Announcement("Dictation cancelled", priority: .medium))
    }

    /// The microphone stayed digitally silent while listening (S4).
    public func noInput(microphone: String) {
        emit(Announcement("No microphone input from \(microphone)", priority: .medium))
    }

    /// An announcement from elsewhere in Halo (the notice center), counted for the key-down interruption; with
    /// the fallback on, a medium one waits while a dictation is likely.
    public func post(_ announcement: Announcement) {
        if defersWhileDictationLikely, announcement.priority == .medium, let likelyUntil, clock.now < likelyUntil {
            held.append(announcement)
            scheduleFlush()
            return
        }
        emit(announcement)
    }

    // MARK: Private

    private func emit(_ announcement: Announcement) {
        lastPost = clock.now
        postAnnouncement(announcement)
    }

    private func scheduleWriting() {
        writingTask = Task { [weak self, clock] in
            await clock.sleep(for: Self.writingDelay)
            guard !Task.isCancelled, let self else { return }
            writingTask = nil
            if case .finalizing = state { emit(Announcement("Writing", priority: .medium)) }
        }
    }

    private func scheduleFlush() {
        guard flushTask == nil, let likelyUntil else { return }
        flushTask = Task { [weak self, clock] in
            await clock.sleep(for: likelyUntil - clock.now)
            guard !Task.isCancelled, let self else { return }
            flushTask = nil
            if let until = self.likelyUntil, clock.now < until {
                scheduleFlush()
                return
            }
            let waiting = held
            held = []
            for announcement in waiting { emit(announcement) }
        }
    }
}
