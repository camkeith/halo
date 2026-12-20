import AppKit
import Carbon
import CoreAudio
import Foundation
import HaloCore
import IOKit.ps
import Synchronization

/// The Mac's side of Always-on's automatic pauses (add-always-on D4): the lock, display, sleep and session, the lid
/// with the built-in microphone, secure typing, a Bluetooth input, a missing microphone, low space and low battery
/// or a critical thermal state. Each source is injectable, so tests drive it without the system. The meeting, the
/// call on speakers, speech and the library are the controller's reasons.
///
/// It runs only while Always-on is on (`start()` to `stop()`): then it watches the notifications, reads secure typing
/// once a second, and space and power every 30 s. Every change of a reason is one `Change` on `changes`. A reason
/// that can clear by itself never depends on the input running, because a paused Always-on has no demand: a missing
/// microphone clears on a device change, a wake or Halo becoming active, and the controller's next try sets it again
/// if the microphone still fails.
@MainActor public final class AlwaysOnEnvironment {
    /// One reason began (`active`) or ended.
    public struct Change: Sendable, Equatable {
        public var reason: PauseReason
        public var active: Bool

        public init(reason: PauseReason, active: Bool) {
            self.reason = reason
            self.active = active
        }
    }

    /// What the notifications say.
    public enum Event: Sendable, Equatable {
        case locked(Bool)
        case displayAsleep(Bool)
        /// The Mac goes to sleep (true) or wakes (false).
        case asleep(Bool)
        /// This login session became active (true) or went to the background (false), as after a user switch.
        case sessionActive(Bool)
        case lid(ClamshellState)
        /// The device list or the default input changed.
        case devicesChanged
        /// Halo became the active app.
        case activated
        /// The hub reported that the input was lost; it dropped every demand.
        case microphoneLost
    }

    /// Battery and heat.
    public struct Power: Sendable, Equatable {
        public var onBattery: Bool
        /// 0 to 100; nil without a battery.
        public var percent: Int?
        public var thermalCritical: Bool

        public init(onBattery: Bool, percent: Int?, thermalCritical: Bool) {
            self.onBattery = onBattery
            self.percent = percent
            self.thermalCritical = thermalCritical
        }

        public static let mains = Power(onBattery: false, percent: nil, thermalCritical: false)
    }

    /// The login session as read now; nil where it cannot be read.
    public struct Session: Sendable, Equatable {
        public var locked: Bool?
        /// The session owns the screen and keyboard (`kCGSessionOnConsoleKey`).
        public var onConsole: Bool?

        public init(locked: Bool?, onConsole: Bool?) {
            self.locked = locked
            self.onConsole = onConsole
        }

        public static let unknown = Session(locked: nil, onConsole: nil)
    }

    public struct Sources: Sendable {
        /// The notifications, mapped to events; called once per `start()`, and the stream ends at `stop()`.
        public var events: @MainActor @Sendable () -> AsyncStream<Event>
        /// The input Always-on would record from, nil when there is none.
        public var resolvedInput: @MainActor @Sendable () -> InputDevice?
        public var microphoneAllowed: @MainActor @Sendable () -> Bool
        public var lid: @MainActor @Sendable () -> ClamshellState
        /// `IsSecureEventInputEnabled()`.
        public var secureInput: @MainActor @Sendable () -> Bool
        /// Free bytes for the library's volume, nil when unknown.
        public var freeSpace: @MainActor @Sendable () -> Int64?
        public var power: @MainActor @Sendable () -> Power
        /// The lock and console state, read at `start()` and at each wake.
        public var session: @MainActor @Sendable () -> Session
        /// Waits one poll period (1 s live); tests pass one that never returns and call `poll()`.
        public var tick: @Sendable () async throws -> Void

        public init(
            events: @escaping @MainActor @Sendable () -> AsyncStream<Event>,
            resolvedInput: @escaping @MainActor @Sendable () -> InputDevice?,
            microphoneAllowed: @escaping @MainActor @Sendable () -> Bool,
            lid: @escaping @MainActor @Sendable () -> ClamshellState,
            secureInput: @escaping @MainActor @Sendable () -> Bool,
            freeSpace: @escaping @MainActor @Sendable () -> Int64?,
            power: @escaping @MainActor @Sendable () -> Power,
            session: @escaping @MainActor @Sendable () -> Session = { .unknown },
            tick: @escaping @Sendable () async throws -> Void
        ) {
            self.events = events
            self.resolvedInput = resolvedInput
            self.microphoneAllowed = microphoneAllowed
            self.lid = lid
            self.secureInput = secureInput
            self.freeSpace = freeSpace
            self.power = power
            self.session = session
            self.tick = tick
        }
    }

    /// Below 2 GB free pauses; above 3 GB resumes.
    public static let diskLowBelow: Int64 = 2_000_000_000
    public static let diskOkAbove: Int64 = 3_000_000_000
    /// On battery at 10 % or less pauses; charging or above 15 % resumes.
    public static let batteryLowAtOrBelow = 10
    public static let batteryOkAbove = 15
    /// Space and power are read every this many ticks.
    public static let slowPollTicks = 30

    /// The reasons that hold now.
    public private(set) var reasons: Set<PauseReason> = []
    public let changes: AsyncStream<Change>
    public private(set) var isStarted = false

    private let sources: Sources
    private let continuation: AsyncStream<Change>.Continuation
    private var eventTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var ticks = 0
    private var secureChecks = 0
    private var lid = ClamshellState.open
    private var input: InputDevice?
    private var microphoneLost = false

    public init(sources: Sources) {
        self.sources = sources
        (changes, continuation) = AsyncStream.makeStream(of: Change.self)
    }

    isolated deinit {
        eventTask?.cancel()
        pollTask?.cancel()
        continuation.finish()
    }

    /// Always-on is on: reads every source now and starts watching. The lock and the session are read now (a launch
    /// can land in a locked or background session); the display and sleep start awake, since Halo is running.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        ticks = 0
        secureChecks = 0
        microphoneLost = false
        lid = sources.lid()
        input = sources.resolvedInput()
        refreshInput()
        readSlow()
        readSession(clearing: true)
        let events = sources.events()
        eventTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.handle(event)
            }
        }
        let tick = sources.tick
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await tick() } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.poll()
            }
        }
    }

    /// Always-on is off: stops watching and clears every reason without reporting it.
    public func stop() {
        isStarted = false
        eventTask?.cancel()
        pollTask?.cancel()
        eventTask = nil
        pollTask = nil
        reasons = []
    }

    /// Applies one notification.
    public func handle(_ event: Event) {
        guard isStarted else { return }
        switch event {
        case .locked(let locked): set(.locked, locked)
        case .displayAsleep(let asleep): set(.displayAsleep, asleep)
        case .asleep(let asleep):
            set(.asleep, asleep)
            if !asleep {
                // A wake into the lock screen pauses before the lock notification, if any, arrives. The read only
                // adds: the unlock and active notifications are what clear them.
                readSession(clearing: false)
                retryMicrophone()
            }
        case .sessionActive(let active): set(.sessionInactive, !active)
        case .lid(let state):
            lid = state
            refreshInput()
        case .devicesChanged:
            input = sources.resolvedInput()
            retryMicrophone()
        case .activated: retryMicrophone()
        case .microphoneLost:
            microphoneLost = true
            refreshInput()
        }
    }

    /// One poll: secure typing every call, space and power every `slowPollTicks` calls.
    func poll() {
        guard isStarted else { return }
        let secure = sources.secureInput()
        secureChecks = secure ? secureChecks + 1 : 0
        if secureChecks >= 2 { set(.secureInput, true) } else if !secure { set(.secureInput, false) }
        ticks += 1
        if ticks % Self.slowPollTicks == 0 { readSlow() }
    }

    private func readSlow() {
        if let free = sources.freeSpace() {
            if free < Self.diskLowBelow {
                set(.diskLow, true)
            } else if free > Self.diskOkAbove {
                set(.diskLow, false)
            }
        }
        let power = sources.power()
        let percent = power.percent ?? 100
        if power.thermalCritical || (power.onBattery && percent <= Self.batteryLowAtOrBelow) {
            set(.batteryLow, true)
        } else if !power.onBattery || percent > Self.batteryOkAbove {
            set(.batteryLow, false)
        }
    }

    /// Reads the lock and console state. At start it sets both ways; later (`clearing` false) it only adds a reason,
    /// since a key missing from the session dictionary must never lift a lock that a notification set.
    private func readSession(clearing: Bool) {
        let session = sources.session()
        if let locked = session.locked, locked || clearing { set(.locked, locked) }
        if let onConsole = session.onConsole, !onConsole || clearing { set(.sessionInactive, !onConsole) }
    }

    /// A device change, a wake or an activation: one new try, without the input running.
    private func retryMicrophone() {
        microphoneLost = false
        input = sources.resolvedInput()
        refreshInput()
    }

    private func refreshInput() {
        set(.microphoneUnavailable, microphoneLost || input == nil || !sources.microphoneAllowed())
        set(.bluetoothMicrophone, input?.transport == .bluetooth)
        set(.lidClosed, lid == .closed && input?.isBuiltIn == true)
    }

    private func set(_ reason: PauseReason, _ active: Bool) {
        let changed = active ? reasons.insert(reason).inserted : reasons.remove(reason) != nil
        if changed { continuation.yield(Change(reason: reason, active: active)) }
    }
}

extension AlwaysOnEnvironment.Sources {
    /// The live sources. `resolvedInput`, `microphoneAllowed` and `freeSpace` come from the app, which knows the
    /// chosen device, the permission and the library's volume.
    public static func live(
        resolvedInput: @escaping @MainActor @Sendable () -> InputDevice?,
        microphoneAllowed: @escaping @MainActor @Sendable () -> Bool,
        freeSpace: @escaping @MainActor @Sendable () -> Int64?
    ) -> Self {
        Self(
            events: { AlwaysOnEnvironment.liveEvents() }, resolvedInput: resolvedInput,
            microphoneAllowed: microphoneAllowed, lid: { ClamshellState.read() },
            secureInput: { IsSecureEventInputEnabled() }, freeSpace: freeSpace,
            power: { AlwaysOnEnvironment.livePower() }, session: { AlwaysOnEnvironment.liveSession() },
            tick: { try await Task.sleep(for: .seconds(1)) })
    }
}

extension AlwaysOnEnvironment {
    /// The workspace, session, lid and device notifications as events. Observers are removed when the stream ends.
    nonisolated static func liveEvents() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
        let workspace = NSWorkspace.shared.notificationCenter
        var entries: [(NotificationCenter, Notification.Name, Event)] = [
            (workspace, NSWorkspace.willSleepNotification, .asleep(true)),
            (workspace, NSWorkspace.didWakeNotification, .asleep(false)),
            (workspace, NSWorkspace.screensDidSleepNotification, .displayAsleep(true)),
            (workspace, NSWorkspace.screensDidWakeNotification, .displayAsleep(false)),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionActive(false)),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionActive(true)),
            (NotificationCenter.default, NSApplication.didBecomeActiveNotification, .activated),
        ]
        // Undocumented names stay out of the store edition, as in the island and dictation (add-macos-testflight D10).
        #if !HALO_APP_STORE
            let distributed = DistributedNotificationCenter.default()
            entries += [
                (distributed, Notification.Name("com.apple.screenIsLocked"), .locked(true)),
                (distributed, Notification.Name("com.apple.screenIsUnlocked"), .locked(false)),
            ]
        #endif
        let tokens = entries.map { center, name, event in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in continuation.yield(event) })
        }
        let listener: AudioObjectPropertyListenerBlock = { _, _ in continuation.yield(.devicesChanged) }
        let observers = Observers(tokens: tokens, listener: listener)
        let lidTask = Task {
            for await state in ClamshellState.changes() { continuation.yield(.lid(state)) }
        }
        continuation.onTermination = { _ in
            lidTask.cancel()
            observers.remove()
        }
        return stream
    }

    /// Holds the notification tokens and the device listener until the stream ends. They are not `Sendable`, so they
    /// live in a `Mutex` and are taken out once by `remove()`.
    private final class Observers: Sendable {
        private struct Held {
            var tokens: [(NotificationCenter, any NSObjectProtocol)]
            var listener: AudioObjectPropertyListenerBlock
        }

        private static let selectors = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices]
        private let held: Mutex<Held?>

        init(
            tokens: sending [(NotificationCenter, any NSObjectProtocol)],
            listener: sending @escaping AudioObjectPropertyListenerBlock
        ) {
            for selector in Self.selectors {
                var address = Self.address(selector)
                AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
            }
            held = Mutex(Held(tokens: tokens, listener: listener))
        }

        func remove() {
            held.withLock { held in
                guard let current = held else { return }
                held = nil
                for (center, token) in current.tokens { center.removeObserver(token) }
                for selector in Self.selectors {
                    var address = Self.address(selector)
                    AudioObjectRemovePropertyListenerBlock(
                        AudioObjectID(kAudioObjectSystemObject), &address, .main, current.listener)
                }
            }
        }

        private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        }
    }

    /// The current session from `CGSessionCopyCurrentDictionary`. The lock key is not documented, so the store
    /// edition leaves it unread, as it does the lock notifications.
    static func liveSession() -> Session {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .unknown }
        let onConsole = info[kCGSessionOnConsoleKey as String] as? Bool
        #if HALO_APP_STORE
            let locked: Bool? = nil
        #else
            let locked = info["CGSSessionScreenIsLocked"] as? Bool ?? false
        #endif
        return Session(locked: locked, onConsole: onConsole)
    }

    /// The internal battery from IOKit and the process's thermal state.
    static func livePower() -> Power {
        let critical = ProcessInfo.processInfo.thermalState == .critical
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return Power(onBattery: false, percent: nil, thermalCritical: critical) }
        for source in list {
            guard
                let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let onBattery = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            let current = description[kIOPSCurrentCapacityKey] as? Int
            let maximum = description[kIOPSMaxCapacityKey] as? Int
            let percent = current.flatMap { current in maximum.map { $0 > 0 ? current * 100 / $0 : current } }
            return Power(onBattery: onBattery, percent: percent, thermalCritical: critical)
        }
        return Power(onBattery: false, percent: nil, thermalCritical: critical)
    }
}
