import AppKit
import Darwin
import Foundation
import HaloCore
import HaloData
import HaloUI
import IOKit.ps

/// Reads the Graph once in the background after the library window has been visible for a minute, so the first visit
/// opens from memory (add-graph-view D1, D6, O9). There is one attempt per window controller, which lives as long as
/// the app. It never waits its turn: a hidden window, a dictation, a meeting, memory pressure or a low battery ends it
/// for this launch, and Graph then opens cold as it always could.
@MainActor final class GraphWarmUp {
    nonisolated static let delay: Duration = .seconds(60)
    nonisolated static let batteryFloor = 20

    nonisolated enum Outcome: String, Equatable, Sendable {
        case warmed, resident, locked, hidden, dictating, meeting, pressure, battery, stopped, failed
    }

    /// The Mac's own state. Tests pass their own.
    struct Conditions {
        var memoryIsTight: @Sendable () -> Bool = GraphWarmUp.memoryIsTight
        var batteryIsLow: @Sendable () -> Bool = GraphWarmUp.batteryIsLow
    }

    /// Nil until the one attempt has ended.
    private(set) var outcome: Outcome?
    private let store: LocalStore
    private let admission: GraphCanvasAdmission
    private weak var library: LibraryWindowModel?
    private let conditions: Conditions
    private let clock: any Clock<Duration>
    private var reader: GraphStore?
    private var settings: GraphWindowSettings?
    private var visible = false
    private var spent = false
    private var timer: Task<Void, Never>?
    private var pressure: (any DispatchSourceMemoryPressure)?

    init(
        store: LocalStore, admission: GraphCanvasAdmission, library: LibraryWindowModel,
        conditions: Conditions = Conditions(), clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.store = store
        self.admission = admission
        self.library = library
        self.conditions = conditions
        self.clock = clock
    }

    isolated deinit {
        timer?.cancel()
        pressure?.cancel()
    }

    /// The window's own reader and date settings, so the first visit asks for exactly what was read.
    func attach(reader: GraphStore, settings: GraphWindowSettings) {
        self.reader = reader
        self.settings = settings
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [reader] in Task { await reader.evict() } }
        source.activate()
        pressure?.cancel()
        pressure = source
        startTimer()
    }

    /// A minute of visibility in a row. Hiding the window starts it over, and ends a read that has begun.
    func setWindowVisible(_ visible: Bool) {
        self.visible = visible
        if visible {
            startTimer()
        } else if !spent {
            timer?.cancel()
            timer = nil
        }
    }

    private func startTimer() {
        guard visible, !spent, timer == nil, reader != nil else { return }
        let clock = self.clock
        timer = Task(priority: .utility) { [weak self] in
            do { try await clock.sleep(for: Self.delay) } catch { return }
            await self?.attempt()
        }
    }

    private func attempt() async {
        guard visible, !spent, let reader, let settings, let library else { return }
        spent = true
        let started = ContinuousClock.now
        let result: Outcome
        if library.state.load != .ready || store.graphPresentationFence.presentationID == nil {
            result = .locked
        } else if let reason = refusal {
            result = reason
        } else {
            // What the Graph section will ask for, whatever section is open now.
            var state = library.state
            state.select(.section(.graph))
            result = await read(reader, state: state, time: settings.globalTime(in: state))
        }
        outcome = result
        let milliseconds = Int((ContinuousClock.now - started) / .milliseconds(1))
        let code = result.rawValue
        HaloLog.ui.notice("graph warm-up outcome=\(code, privacy: .public) ms=\(milliseconds, privacy: .public)")
    }

    private func read(_ reader: GraphStore, state: LibraryWindowState, time: GraphTimeFilter) async -> Outcome {
        do {
            let request = GraphSectionModel.Request(state, time: time, focus: nil)
            let scope = try await request.sourceScope(in: store).scope
            let read = try await reader.warm(scope: scope, time: time) { [weak self] in
                guard let self else { return false }
                return await self.refusal == nil
            }
            return read ? .warmed : .resident
        } catch is CancellationError {
            return refusal ?? .stopped
        } catch {
            return .failed
        }
    }

    /// Why background reading may not run now. Asked before the attempt and before each page of it.
    private var refusal: Outcome? {
        if !visible { return .hidden }
        if !admission.allowed || admission.shouldPause?() == true { return .dictating }
        if admission.isRecordingMeeting?() == true { return .meeting }
        if conditions.memoryIsTight() { return .pressure }
        if conditions.batteryIsLow() { return .battery }
        return nil
    }

    /// The kernel's current level: 1 is normal, 2 a warning and 4 critical. An unreadable level counts as tight.
    nonisolated static func memoryIsTight() -> Bool {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return true }
        return level > 1
    }

    /// Below 20 percent without a charger. A battery that cannot be read counts as low.
    nonisolated static func batteryIsLow() -> Bool {
        guard !VaultExchange.isOnACPower() else { return false }
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return true }
        for source in sources {
            guard let details = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                let current = details[kIOPSCurrentCapacityKey] as? Int, let full = details[kIOPSMaxCapacityKey] as? Int
            else { continue }
            return isLow(current: current, full: full)
        }
        return true
    }

    nonisolated static func isLow(current: Int, full: Int) -> Bool {
        full <= 0 || current * 100 < full * batteryFloor
    }
}
