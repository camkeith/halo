import AppKit
import CoreAudio
import Darwin
import Synchronization

/// What the call detector sees now (add-meeting-capture D12): the non-Halo processes running input, those running
/// input and output, whether the output route is headphones, and the meeting candidates.
public struct CallActivity: Sendable, Equatable {
    public var input: [AudioProcess]
    public var inputAndOutput: [AudioProcess]
    public var headphones: Bool
    public var candidates: [CallCandidate]

    public static let idle = CallActivity(input: [], inputAndOutput: [], headphones: false, candidates: [])

    public init(input: [AudioProcess], inputAndOutput: [AudioProcess], headphones: Bool, candidates: [CallCandidate]) {
        self.input = input
        self.inputAndOutput = inputAndOutput
        self.headphones = headphones
        self.candidates = candidates
    }
}

/// A process that may be in a call: it has run input for 5 s and is a known meeting app, or any other app while a
/// calendar event with a meeting link is in progress. The app id and name are never logged (D21).
public struct CallCandidate: Sendable, Equatable {
    public var pid: pid_t
    /// The app's bundle ID, with known helper IDs mapped to their owning app.
    public var appID: String?
    /// The name the offer shows: "Zoom is using your mic."
    public var name: String
    /// True when the candidate came from the calendar rule rather than the known list.
    public var byCalendar: Bool

    public init(pid: pid_t, appID: String?, name: String, byCalendar: Bool) {
        self.pid = pid
        self.appID = appID
        self.name = name
        self.byCalendar = byCalendar
    }
}

/// The process list plus change callbacks: the live one listens to Core Audio, tests pass a fake.
public protocol AudioProcessWatcher: AudioProcessList {
    /// Calls `onChange` when the process list or any process's running input or output changes, until
    /// `stopWatching()`.
    func startWatching(_ onChange: @escaping @Sendable () -> Void)
    func stopWatching()
}

/// Finds calls from Core Audio process objects (add-meeting-capture D12): property listeners, no polling, no
/// Accessibility read and no Screen Recording. It never records: the coordinator offers, the owner decides.
public actor CallDetector {
    /// How long a process runs input before it is a candidate.
    public static let candidateSeconds = 5.0

    /// Known meeting apps and browsers, including separate release channels.
    static let knownApps: [(id: String, name: String)] = [
        ("us.zoom.xos", "Zoom"),
        ("com.microsoft.teams2", "Microsoft Teams"),
        ("com.cisco.webexmeetingsapp", "Webex"),
        ("Cisco-Systems.Spark", "Webex"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.hnc.Discord", "Discord"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.google.Chrome.canary", "Google Chrome Canary"),
        ("com.apple.Safari", "Safari"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("company.thebrowser.Browser", "Arc"),
    ]

    /// Only an exact app or helper ID identifies a known app.
    public static func knownApp(for bundleID: String?) -> (id: String, name: String)? {
        guard let bundleID else { return nil }
        let appID = helperOwners[bundleID] ?? bundleID
        guard let known = knownApps.first(where: { $0.id == appID }) else { return nil }
        return (known.id, known.name)
    }

    static func sharedWebKitProcess(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleID == "com.apple.WebKit" || bundleID.hasPrefix("com.apple.WebKit.")
    }

    private static let helperOwners: [String: String] = {
        let chromiumApps = [
            "com.google.Chrome", "com.google.Chrome.canary", "com.microsoft.edgemac",
            "com.microsoft.teams2", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "company.thebrowser.Browser",
        ]
        let chromiumHelpers = ["helper", "helper.gpu", "helper.plugin", "helper.renderer"]
        var owners: [String: String] = [:]
        for app in chromiumApps {
            for helper in chromiumHelpers { owners["\(app).\(helper)"] = app }
        }
        for helper in [
            "us.zoom.ZoomMeeting", "us.zoom.ZoomHybridConf", "us.zoom.ZoomCefHelper",
            "us.zoom.ZoomCefHelper.gpu", "us.zoom.ZoomCefHelper.plugin", "us.zoom.ZoomCefHelper.renderer",
        ] {
            owners[helper] = "us.zoom.xos"
        }
        return owners
    }()

    private enum CalendarCheck {
        case pending(UUID)
        case done(linked: Bool)

        func isPending(_ request: UUID) -> Bool {
            guard case .pending(let current) = self else { return false }
            return current == request
        }
    }

    private let source: any AudioProcessWatcher
    private let ownPID: pid_t
    private let headphones: @Sendable () -> Bool
    private let linkedEventInProgress: @Sendable () async -> Bool
    private let appName: @Sendable (AudioProcess) -> String
    private let now: @Sendable () -> Double
    private let wait: @Sendable (Double) async -> Void

    /// When each process started running input, by pid.
    private var inputSince: [pid_t: Double] = [:]
    /// The calendar answer for each unknown process that crossed 5 s, kept while it runs input.
    private var calendar: [pid_t: CalendarCheck] = [:]
    private var processes: [AudioProcess] = []
    private var wake: Task<Void, Never>?
    /// When the wake timer fires, in `now` seconds; nil while no process waits for its 5 s mark.
    private(set) var nextWake: Double?
    private let continuation: AsyncStream<CallActivity>.Continuation

    /// The last published activity.
    public private(set) var activity = CallActivity.idle
    /// Every change of `activity`, for the meeting coordinator.
    public nonisolated let activities: AsyncStream<CallActivity>

    /// `linkedEventInProgress` is called at most once per process outside the known list each time it crosses 5 s
    /// of input (D13). `now` is seconds on a monotonic clock and `wait` sleeps that many seconds; tests pass both.
    public init(
        source: any AudioProcessWatcher = CoreAudioProcessWatcher(),
        ownPID: pid_t = getpid(),
        headphones: @escaping @Sendable () -> Bool = { OutputRoute.current() == .headphones },
        linkedEventInProgress: @escaping @Sendable () async -> Bool,
        appName: @escaping @Sendable (AudioProcess) -> String = CallDetector.runningAppName,
        now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
        wait: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.source = source
        self.ownPID = ownPID
        self.headphones = headphones
        self.linkedEventInProgress = linkedEventInProgress
        self.appName = appName
        self.now = now
        self.wait = wait
        (activities, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        wake?.cancel()
        continuation.finish()
    }

    /// Starts listening and reads the list once.
    public func start() async {
        source.startWatching { [weak self] in
            Task { await self?.refresh() }
        }
        await refresh()
    }

    public func stop() {
        source.stopWatching()
        wake?.cancel()
        wake = nil
        nextWake = nil
    }

    /// Reads the process list and publishes the activity; called on every listener callback and at each 5 s mark.
    public func refresh() async {
        let time = now()
        processes = source.processes().filter { $0.pid != ownPID }
        // Safari and other WKWebView clients can use the same WebKit executables. Keep their raw audio activity
        // for meeting lifecycle decisions, but do not identify an app or query Calendar on their behalf.
        let attributable = processes.filter { $0.runsInput && !Self.sharedWebKitProcess($0.bundleID) }
        let running = Set(attributable.map(\.pid))
        inputSince = inputSince.filter { running.contains($0.key) }
        calendar = calendar.filter { running.contains($0.key) }
        for pid in running where inputSince[pid] == nil { inputSince[pid] = time }

        let due = attributable.filter { process in
            Self.knownApp(for: process.bundleID) == nil && calendar[process.pid] == nil
                && time - (inputSince[process.pid] ?? time) >= Self.candidateSeconds
        }
        publish(at: time)
        scheduleWake(at: time)
        guard !due.isEmpty else { return }

        let request = UUID()
        for process in due { calendar[process.pid] = .pending(request) }
        for process in due {
            guard calendar[process.pid]?.isPending(request) == true else { continue }
            let linked = await linkedEventInProgress()
            if calendar[process.pid]?.isPending(request) == true {
                calendar[process.pid] = .done(linked: linked)
            }
        }
        publish(at: now())
    }

    private func publish(at time: Double) {
        let input = processes.filter(\.runsInput)
        let candidates = input.compactMap { process -> CallCandidate? in
            guard let since = inputSince[process.pid], time - since >= Self.candidateSeconds else { return nil }
            if let known = Self.knownApp(for: process.bundleID) {
                return CallCandidate(pid: process.pid, appID: known.id, name: known.name, byCalendar: false)
            }
            guard case .done(linked: true) = calendar[process.pid] else { return nil }
            return CallCandidate(
                pid: process.pid, appID: process.bundleID, name: appName(process), byCalendar: true)
        }
        let next = CallActivity(
            input: input, inputAndOutput: input.filter(\.runsOutput), headphones: headphones(),
            candidates: candidates)
        guard next != activity else { return }
        activity = next
        continuation.yield(next)
    }

    /// One timer for the next process to reach 5 s of input; nothing is scheduled while no process waits for it.
    private func scheduleWake(at time: Double) {
        wake?.cancel()
        wake = nil
        nextWake = nil
        let deadlines = inputSince.values.map { $0 + Self.candidateSeconds }.filter { $0 > time }
        guard let deadline = deadlines.min() else { return }
        nextWake = deadline
        let wait = self.wait
        wake = Task { [weak self] in
            await wait(deadline - time)
            guard !Task.isCancelled else { return }
            await self?.refresh()
        }
    }

    /// The running app's name, or the last part of its bundle id.
    public static let runningAppName: @Sendable (AudioProcess) -> String = { process in
        if let name = NSRunningApplication(processIdentifier: process.pid)?.localizedName, !name.isEmpty {
            return name
        }
        return process.bundleID?.split(separator: ".").last.map(String.init) ?? "An app"
    }
}

/// The live process watcher: listeners on `kAudioHardwarePropertyProcessObjectList` and on each process object's
/// running input and output. Listeners only, no polling.
public final class CoreAudioProcessWatcher: AudioProcessWatcher, Sendable {
    private typealias Listener =
        @Sendable @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void

    private struct Listening {
        var onChange: (@Sendable () -> Void)?
        var system: Listener?
        var objects: [AudioObjectID: Listener] = [:]
    }

    private static let processSelectors = [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput]

    private let list = CoreAudioProcessList()
    private let queue = DispatchQueue(label: "halo.call-detector")
    private let state = Mutex(Listening())

    public init() {}

    deinit { stopWatching() }

    public func processes() -> [AudioProcess] { list.processes() }

    public func startWatching(_ onChange: @escaping @Sendable () -> Void) {
        stopWatching()
        let system: Listener = { [weak self] _, _ in
            self?.syncObjects()
            self?.notify()
        }
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        guard
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, system)
                == noErr
        else { return }
        state.withLock {
            $0.onChange = onChange
            $0.system = system
        }
        syncObjects()
    }

    public func stopWatching() {
        let (system, objects) = state.withLock { state in
            defer { state = Listening() }
            return (state.system, state.objects)
        }
        if let system {
            var address = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, system)
        }
        for (object, block) in objects { Self.remove(block, from: object, queue: queue) }
    }

    private func notify() {
        state.withLock { $0.onChange }?()
    }

    /// Adds listeners to new process objects and forgets those of objects that are gone. A gone object's listeners
    /// went with it: removing them would only make Core Audio log an unknown object at every process exit.
    private func syncObjects() {
        let current = Set(CoreAudioProcessList.objectIDs())
        let added = state.withLock { state -> [AudioObjectID] in
            guard state.system != nil else { return [] }
            state.objects = state.objects.filter { current.contains($0.key) }
            return current.filter { state.objects[$0] == nil }
        }
        for object in added {
            let block: Listener = { [weak self] _, _ in self?.notify() }
            var registered = false
            for selector in Self.processSelectors {
                var address = Self.address(selector)
                if AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr { registered = true }
            }
            if registered { state.withLock { $0.objects[object] = block } }
        }
    }

    private static func remove(_ block: @escaping Listener, from object: AudioObjectID, queue: DispatchQueue) {
        for selector in processSelectors {
            var address = address(selector)
            AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
}
