import AVFoundation
import AppKit
import CoreAudio
import HaloCore
import HaloPlatform
import Observation

/// The live dictation pipeline (add-dictation design.md D3, D6, D8): one `DictationController` over the real key
/// listener, capture, speech service and insertion engine, created once by `AppDelegate` after the
/// `SpeechServiceClient`, never for a test host or a snapshot run.
///
/// It keeps the listener in step with the health monitor's hotkey readiness (created when listening is allowed,
/// removed when it is not, so the tap never asks macOS for a permission the user has not given), recreates the tap
/// after wake and when the user session becomes active, ends a session when the Mac sleeps, and prepares capture
/// again on wake, the Microphone grant, a microphone setting change, a device change and a lid change.
///
/// Dictation records through the `.dictation` client of the app's one `CaptureHub` (add-capture-hub D1, D11); the
/// hub sleeps after the controller ends its session and wakes before the controller prepares again (D9).
final class DictationWiring {
    let controller: DictationController
    /// The app's one microphone input, shared with onboarding and the Settings meter (add-capture-hub D1).
    let hub: CaptureHub
    let settings: DictationSettings
    /// The cleanup settings the controller reads and Settings writes (add-dictation-cleanup D10).
    let cleanupSettings: CleanupSettings
    /// The speech service's cleanup model host, shared by the controller, Try it and the Debug transcribe run (D9).
    let cleaner: DictationCleaner
    /// Use names on screen and Learn from my corrections (add-personalization D16).
    let personalization: PersonalizationSettings
    /// The dictionary and snippets dictation copies at key-down, and the way back to the store (D3, D12).
    let vocabulary: PersonalizationSnapshot
    /// The one spell checker memo, shared by dictation and Teach Halo (D5).
    let commonWords: SpellCheckerCommonWords
    /// The Teach Halo shortcut's action, set by the app once Teach Halo is wired (add-personalization D13).
    var teachHalo: @MainActor () -> Void = {}
    /// The Switch language shortcut's action, set with the Language menus (add-writing-styles-and-languages D7).
    var switchLanguage: @MainActor () -> Void = {}
    /// The controller's insertion engine and AX client, shared with the Debug insert-after-transcribe run (D16).
    let inserter: TextInserter
    let accessibility: LiveAccessibilityClient
    /// The recorded Open Today chord fired (add-notes-editor D16); the App opens today's note with Halo activated.
    var openToday: @MainActor () -> Void = {}
    private let tap: KeyEventTap
    private let monitor: HealthMonitor
    private let chromium: ChromiumAccessibility
    private var hotkeyReady: Bool?
    /// Whether `startListening` has been asked to run. It stays false until the current terms are accepted.
    private var listenerRunning = false
    /// Halo's inactive time since the listener started, for Settings' "not noticed" row (D3, D11).
    private var inactive = InactiveTime()
    private var microphone: MicrophoneAccess?
    private var inputs: InputEnvironment?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var lidChanges: Task<Void, Never>?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private static let deviceAddresses = [
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain),
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain),
    ]

    /// `allowsModel` is the self-tests' S1-mini gate (add-model-self-test D10), read by dictation, Try it and history's
    /// Retry through the one cleaner; `engineRoute` turns the stored pin into the engine sessions prefer (D9).
    init(
        monitor: HealthMonitor, speech: SpeechServiceClient, hub: CaptureHub, history: DictationHistorySink,
        workAdmission: DictationWorkAdmission,
        allowsModel: @escaping @Sendable () -> Bool,
        engineRoute: @escaping @MainActor (SpeechEngineID?) -> SpeechEngineID?
    ) {
        self.monitor = monitor
        self.hub = hub
        let tap = KeyEventTap(workAdmission: workAdmission)
        self.tap = tap
        // The Globe key's action from the health report, so a key event never reads preferences.
        let settings = DictationSettings(
            defaults: .standard, globe: { [weak monitor] in monitor?.report.globe ?? .doNothing })
        self.settings = settings
        let cleanupSettings = CleanupSettings(defaults: .standard)
        self.cleanupSettings = cleanupSettings
        let cleaner = DictationCleaner.live(speech, allowsModel: allowsModel)
        self.cleaner = cleaner
        let personalization = PersonalizationSettings(defaults: .standard)
        self.personalization = personalization
        let commonWords = SpellCheckerCommonWords()
        self.commonWords = commonWords
        let vocabulary = PersonalizationSnapshot(commonWords: commonWords, language: { settings.mainLanguage })
        self.vocabulary = vocabulary
        cleanupSettings.onStyleSigns = { id, kind, signs in vocabulary.styleSigns(signs, kind: kind, from: id) }
        // One client per process: its init sets the AX messaging timeout for every element Halo messages (D8).
        let accessibility = LiveAccessibilityClient()
        self.accessibility = accessibility
        let inserter = TextInserter.live(
            sourceBundleID: Bundle.main.bundleIdentifier ?? "", accessibility: accessibility)
        // A focused note editor takes the words in process, first-party, before any other route (add-notes-editor D8).
        inserter.ownTarget = { OwnTextTargetProvider.current() }
        self.inserter = inserter
        let shortcuts = DictationShortcuts.live
        // The output route is read off the hotkey path and cached for the announcer (improve-notch-island D18).
        let route = OutputRouteCache()
        route.start()
        let clock = SystemInsertionClock()
        controller = DictationController(
            DictationController.Dependencies(
                source: tap,
                hotkeys: { CarbonSessionHotkeys(onPress: $0) },
                shortcuts: shortcuts.lookup,
                settings: settings,
                capture: Self.capture(hub),
                microphoneAccess: { MicrophoneAccess(AVCaptureDevice.authorizationStatus(for: .audio)) },
                inputs: { InputEnvironment.current() },
                transcriber: .live(speech),
                cleaner: cleaner,
                cleanupSettings: cleanupSettings,
                lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled },
                inserter: inserter,
                accessibility: accessibility,
                scope: ControlPermission.liveScope,
                trusted: ControlPermission.trusted(forBundleID:),
                frontmost: { FrontmostApp.current() },
                isActive: { NSApp.isActive },
                voiceOverRunning: { NSWorkspace.shared.isVoiceOverEnabled },
                announcer: .live(route: route, settings: settings, clock: clock),
                clock: clock,
                history: vocabulary.sink(wrapping: history),
                preferredEngine: { engineRoute(settings.speechPin) },
                personalization: personalization,
                commonWords: commonWords,
                glossary: { vocabulary.glossary },
                snippets: { vocabulary.snippets },
                snippetClipboard: { inserter.mayReadClipboard ? PasteboardReading.live.read().string : nil },
                learned: { id, pairs in vocabulary.learned(pairs, from: id) },
                termsAccepted: { TermsAssent(defaults: .standard).acceptsCurrent }))
        chromium = ChromiumAccessibility(accessibility: accessibility, typingAllowed: Self.typingAllowed)
        // The app whose remembered language a dictation started now uses: the same one the controller aims at
        // (add-writing-styles-and-languages D7).
        settings.frontApp = { [weak self] in self?.dictationApp?.bundleID }

        shortcuts.handlers.dictation = { [weak self] action in
            switch action {
            case .teachHalo: self?.teachHalo()
            case .switchLanguage: self?.switchLanguage()
            default: self?.controller.shortcutPressed(action)
            }
        }
        // Open Today goes to the App, not the dictation controller (add-notes-editor D16).
        shortcuts.handlers.openToday = { [weak self] in self?.openToday() }
        shortcuts.install()
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification) { wiring in
            wiring.controller.systemWillSleep()
            wiring.hub.systemWillSleep()
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { wiring in
            wiring.tap.recreate(reason: .wake)
            wiring.hub.systemDidWake()
            wiring.controller.prepareCapture()
        }
        // The learning record lives only while its app stays in front, the screen stays unlocked and learning stays on
        // (add-personalization D12).
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) { wiring in
            wiring.controller.dropInsertionRecord(unlessIn: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        }
        // Undocumented names stay out of the store edition, which reads no field and so keeps no record (D10).
        #if !HALO_APP_STORE
            observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { wiring in
                wiring.controller.dropInsertionRecord()
            }
        #endif
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidBecomeActiveNotification) { wiring in
            wiring.tap.recreate(reason: .session)
        }
        observe(NotificationCenter.default, NSApplication.didResignActiveNotification) { wiring in
            wiring.inactive.resignActive(at: Date())
        }
        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) { wiring in
            wiring.inactive.becomeActive(at: Date())
        }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.inputsChanged() }
        }
        deviceListener = listener
        for var address in Self.deviceAddresses {
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        lidChanges = Task { [weak self] in
            for await _ in ClamshellState.changes() { self?.controller.prepareCapture() }
        }
        inputs = InputEnvironment.current()
        healthChanged()
        observeHealth()
        observeMicrophoneSetting()
        observeLearning()
    }

    /// The app a dictation started now goes to: Halo while its composer has the focus, else the one in front.
    var dictationApp: FrontmostApp? { controller.inProcessTarget?()?.app ?? FrontmostApp.current() }

    /// History's Retry and recovery clean with the controller's settings and cleaner (add-dictation-cleanup D11).
    var retryCleanup: DictationRetryCleanup {
        DictationRetryCleanup(
            settings: cleanupSettings, cleaner: cleaner,
            lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled }, clock: SystemInsertionClock())
    }

    isolated deinit {
        lidChanges?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
        if let deviceListener {
            for var address in Self.deviceAddresses {
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject), &address, .main, deviceListener)
            }
        }
        controller.stopListening()
    }

    /// Halo's inactive time in total since the listener started, in seconds.
    var inactiveSeconds: TimeInterval { inactive.seconds(at: Date()) }

    /// The hub's `.dictation` client; in Debug, `-HaloLegacyCapture YES` passes the legacy capture instead, the
    /// paired baseline (add-capture-hub D11).
    private static func capture(_ hub: CaptureHub) -> any MicrophoneCapturing {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "HaloLegacyCapture") {
                HaloLog.app.notice("capture path=legacy")
                return MicrophoneCapture()
            }
        #endif
        return hub.client(role: .dictation)
    }

    /// Typing is allowed for this app: every app, or a chosen app on 27.3 (D8).
    static func typingAllowed(_ app: FrontmostApp) -> Bool {
        switch ControlPermission.liveScope() {
        case .full: true
        case .chosenAppsOnly: app.bundleID.map(ControlPermission.trusted(forBundleID:)) ?? false
        case .notGranted: false
        }
    }

    /// The listener follows hotkey readiness and a recorded acceptance of the current terms (update-legal-terms
    /// OD-15). Capture is prepared again when the Microphone grant changes.
    private func healthChanged() {
        syncHotkeyListener()
        let report = monitor.report
        if report.microphone != microphone {
            microphone = report.microphone
            controller.prepareCapture()
        }
    }

    /// Starts the hotkey listener once the current terms are accepted, including a relaunch after Welcome was closed.
    func termsAcceptanceChanged() {
        syncHotkeyListener()
    }

    /// Onboarding's 27.3 Input Monitoring step creates the tap before hotkey readiness, and only after acceptance.
    func startListenerIfAccepted() {
        guard TermsAssent(defaults: .standard).acceptsCurrent else { return }
        controller.startListening()
        listenerRunning = controller.listener == .listening
    }

    /// Listening from the health monitor waits for hotkey permission and a current acceptance record. A missing or
    /// older record turns the listener off. Onboarding may create the tap before hotkey readiness; a report that
    /// stays unready does not take that tap down.
    private func syncHotkeyListener() {
        let ready = monitor.report.hotkeyReady
        let accepted = TermsAssent(defaults: .standard).acceptsCurrent
        let readyChanged = ready != hotkeyReady
        if readyChanged {
            hotkeyReady = ready
            if !ready {
                // No tap is created without the permission, so asking for it stays onboarding's (D3).
                HaloLog.app.notice("hotkey tap=unavailable reason=permission")
            }
        }
        guard accepted else {
            guard listenerRunning else { return }
            controller.stopListening()
            listenerRunning = false
            return
        }
        if ready && (readyChanged || !listenerRunning) {
            let wasRunning = listenerRunning
            controller.startListening()
            listenerRunning = controller.listener == .listening
            if listenerRunning, !wasRunning {
                inactive.reset(at: Date(), active: NSApp.isActive)
            }
            return
        }
        if readyChanged, !ready {
            controller.stopListening()
            listenerRunning = false
        }
    }

    /// A default input or device list change that changes what capture would resolve prepares it again; a callback
    /// that changed nothing (CoreAudio also reports its own aggregate devices) does not rebuild the engine.
    private func inputsChanged() {
        let current = InputEnvironment.current()
        guard current != inputs else { return }
        inputs = current
        controller.prepareCapture()
    }

    private func observeHealth() {
        withObservationTracking {
            _ = monitor.report
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.healthChanged()
                self?.observeHealth()
            }
        }
    }

    private func observeMicrophoneSetting() {
        withObservationTracking {
            _ = settings.microphone
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.controller.prepareCapture()
                self?.observeMicrophoneSetting()
            }
        }
    }

    private func observeLearning() {
        withObservationTracking {
            _ = personalization.learn
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if !self.personalization.learn { self.controller.dropInsertionRecord() }
                self.observeLearning()
            }
        }
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        _ action: @escaping @MainActor (DictationWiring) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }
}

/// The time Halo was not the active app since a moment, summed from activation notifications, with no timer
/// (add-dictation D3 "Delivery evidence", D11 Status).
struct InactiveTime: Equatable {
    private var total: TimeInterval = 0
    private var inactiveSince: Date?

    /// Starts counting again from zero; `active` is whether Halo is the active app now.
    mutating func reset(at now: Date, active: Bool) {
        total = 0
        inactiveSince = active ? nil : now
    }

    mutating func resignActive(at now: Date) {
        if inactiveSince == nil { inactiveSince = now }
    }

    mutating func becomeActive(at now: Date) {
        guard let since = inactiveSince else { return }
        total += max(0, now.timeIntervalSince(since))
        inactiveSince = nil
    }

    /// The total so far, including a stretch still running.
    func seconds(at now: Date) -> TimeInterval {
        total + (inactiveSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }
}
