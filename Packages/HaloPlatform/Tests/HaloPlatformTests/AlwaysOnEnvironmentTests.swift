import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Always-on's automatic pauses from the Mac (add-always-on D4, task 3.4), with every source faked: no test reads the
/// system, starts the microphone or waits for a timer.
@MainActor @Suite struct AlwaysOnEnvironmentTests {
    static let builtIn = InputDevice(name: "MacBook Pro Microphone", uid: "builtin", transport: .builtIn)
    static let bluetooth = InputDevice(name: "Headset", uid: "bt", transport: .bluetooth)
    static let usb = InputDevice(name: "USB Microphone", uid: "usb", transport: .wired)

    /// What the fake sources answer; tests change it between calls.
    @MainActor final class World {
        var input: InputDevice? = AlwaysOnEnvironmentTests.builtIn
        var allowed = true
        var lid = ClamshellState.open
        var secure = false
        var free: Int64? = 100_000_000_000
        var power = AlwaysOnEnvironment.Power.mains
        var secureReads = 0
        var resolves = 0
        var events: AsyncStream<AlwaysOnEnvironment.Event>.Continuation?
    }

    static func make(_ world: World) -> AlwaysOnEnvironment {
        AlwaysOnEnvironment(
            sources: .init(
                events: {
                    let (stream, continuation) = AsyncStream.makeStream(of: AlwaysOnEnvironment.Event.self)
                    world.events = continuation
                    return stream
                },
                resolvedInput: {
                    world.resolves += 1
                    return world.input
                },
                microphoneAllowed: { world.allowed }, lid: { world.lid },
                secureInput: {
                    world.secureReads += 1
                    return world.secure
                },
                freeSpace: { world.free }, power: { world.power },
                tick: { try await Task.sleep(for: .seconds(3_600)) }))
    }

    /// Runs the slow checks (space and power) once.
    static func slowPoll(_ environment: AlwaysOnEnvironment) {
        for _ in 0..<AlwaysOnEnvironment.slowPollTicks { environment.poll() }
    }

    @Test func aQuietMacHasNoReason() {
        let environment = Self.make(World())
        environment.start()
        #expect(environment.reasons.isEmpty)
        #expect(environment.isStarted)
    }

    @Test func theLockDisplaySleepAndSessionPauseAndResume() {
        let environment = Self.make(World())
        environment.start()
        let rows: [(AlwaysOnEnvironment.Event, AlwaysOnEnvironment.Event, PauseReason)] = [
            (.locked(true), .locked(false), .locked),
            (.displayAsleep(true), .displayAsleep(false), .displayAsleep),
            (.asleep(true), .asleep(false), .asleep),
            (.sessionActive(false), .sessionActive(true), .sessionInactive),
        ]
        for (begin, end, reason) in rows {
            environment.handle(begin)
            #expect(environment.reasons == [reason])
            environment.handle(end)
            #expect(environment.reasons.isEmpty)
        }
    }

    @Test func theLidPausesOnlyWithTheBuiltInMicrophone() {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        environment.handle(.lid(.closed))
        #expect(environment.reasons == [.lidClosed])
        environment.handle(.lid(.open))
        #expect(environment.reasons.isEmpty)
        // Closed with a USB microphone: it keeps recording; switching to the built-in one pauses it.
        world.input = Self.usb
        environment.handle(.devicesChanged)
        environment.handle(.lid(.closed))
        #expect(environment.reasons.isEmpty)
        world.input = Self.builtIn
        environment.handle(.devicesChanged)
        #expect(environment.reasons == [.lidClosed])
        world.input = Self.usb
        environment.handle(.devicesChanged)
        #expect(environment.reasons.isEmpty)
    }

    @Test func aClosedLidAtStartIsRead() {
        let world = World()
        world.lid = .closed
        let environment = Self.make(world)
        environment.start()
        #expect(environment.reasons == [.lidClosed])
    }

    @Test func aBluetoothMicrophonePauses() {
        let world = World()
        world.input = Self.bluetooth
        let environment = Self.make(world)
        environment.start()
        #expect(environment.reasons == [.bluetoothMicrophone])
        world.input = Self.builtIn
        environment.handle(.devicesChanged)
        #expect(environment.reasons.isEmpty)
    }

    @Test func secureTypingNeedsTwoChecksInARow() {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        world.secure = true
        environment.poll()
        #expect(environment.reasons.isEmpty)
        world.secure = false
        environment.poll()
        world.secure = true
        environment.poll()
        #expect(environment.reasons.isEmpty)
        environment.poll()
        #expect(environment.reasons == [.secureInput])
        environment.poll()
        #expect(environment.reasons == [.secureInput])
        world.secure = false
        environment.poll()
        #expect(environment.reasons.isEmpty)
    }

    @Test func secureTypingIsReadOnlyWhileOn() {
        let world = World()
        let environment = Self.make(world)
        environment.poll()
        #expect(world.secureReads == 0)
        environment.start()
        environment.poll()
        #expect(world.secureReads == 1)
        environment.stop()
        environment.poll()
        environment.handle(.locked(true))
        #expect(world.secureReads == 1)
        #expect(environment.reasons.isEmpty)
    }

    @Test func diskSpaceHasTwoEdges() {
        let world = World()
        world.free = 2_000_000_000
        let environment = Self.make(world)
        environment.start()
        // Exactly 2 GB is not below 2 GB.
        #expect(environment.reasons.isEmpty)
        world.free = 1_999_999_999
        Self.slowPoll(environment)
        #expect(environment.reasons == [.diskLow])
        // Between the edges the reason holds.
        world.free = 3_000_000_000
        Self.slowPoll(environment)
        #expect(environment.reasons == [.diskLow])
        world.free = 3_000_000_001
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
        // Between the edges a clear state stays clear.
        world.free = 2_500_000_000
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
        // An unknown answer changes nothing.
        world.free = 1
        Self.slowPoll(environment)
        world.free = nil
        Self.slowPoll(environment)
        #expect(environment.reasons == [.diskLow])
    }

    @Test func spaceAndPowerAreReadEveryThirtyTicks() {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        world.free = 1
        for _ in 0..<(AlwaysOnEnvironment.slowPollTicks - 1) { environment.poll() }
        #expect(environment.reasons.isEmpty)
        environment.poll()
        #expect(environment.reasons == [.diskLow])
    }

    @Test func batteryHasTwoEdges() {
        let world = World()
        world.power = .init(onBattery: true, percent: 11, thermalCritical: false)
        let environment = Self.make(world)
        environment.start()
        #expect(environment.reasons.isEmpty)
        world.power.percent = 10
        Self.slowPoll(environment)
        #expect(environment.reasons == [.batteryLow])
        world.power.percent = 15
        Self.slowPoll(environment)
        #expect(environment.reasons == [.batteryLow])
        world.power.percent = 16
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
        world.power.percent = 12
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
        // Charging clears it at any level.
        world.power.percent = 5
        Self.slowPoll(environment)
        #expect(environment.reasons == [.batteryLow])
        world.power.onBattery = false
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
    }

    @Test func aCriticalThermalStatePausesWhileCharging() {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        world.power = .init(onBattery: false, percent: 90, thermalCritical: true)
        Self.slowPoll(environment)
        #expect(environment.reasons == [.batteryLow])
        world.power.thermalCritical = false
        Self.slowPoll(environment)
        #expect(environment.reasons.isEmpty)
    }

    @Test func noMicrophonePermissionOrDevicePauses() {
        let world = World()
        world.allowed = false
        let environment = Self.make(world)
        environment.start()
        #expect(environment.reasons == [.microphoneUnavailable])
        world.allowed = true
        environment.handle(.activated)
        #expect(environment.reasons.isEmpty)
        world.input = nil
        environment.handle(.devicesChanged)
        #expect(environment.reasons == [.microphoneUnavailable])
        world.input = Self.usb
        environment.handle(.devicesChanged)
        #expect(environment.reasons.isEmpty)
    }

    /// A lost input clears on a device change, a wake or an activation, without the input running first; the
    /// controller's next try sets it again if the microphone still fails.
    @Test func aLostMicrophoneClearsOnADeviceChangeAWakeOrAnActivation() {
        for retry in [AlwaysOnEnvironment.Event.devicesChanged, .asleep(false), .activated] {
            let environment = Self.make(World())
            environment.start()
            environment.handle(.microphoneLost)
            #expect(environment.reasons == [.microphoneUnavailable])
            // Other events never clear it.
            environment.handle(.locked(true))
            environment.handle(.locked(false))
            environment.handle(.lid(.open))
            #expect(environment.reasons == [.microphoneUnavailable])
            environment.handle(retry)
            #expect(environment.reasons.isEmpty, "\(retry)")
            environment.handle(.microphoneLost)
            #expect(environment.reasons == [.microphoneUnavailable])
        }
    }

    @Test func changesAreReportedOncePerEdge() async {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        environment.handle(.locked(true))
        environment.handle(.locked(true))
        environment.handle(.displayAsleep(true))
        environment.handle(.locked(false))
        environment.stop()
        var seen: [AlwaysOnEnvironment.Change] = []
        for await change in environment.changes {
            seen.append(change)
            if seen.count == 3 { break }
        }
        #expect(
            seen == [
                .init(reason: .locked, active: true), .init(reason: .displayAsleep, active: true),
                .init(reason: .locked, active: false),
            ])
    }

    @Test func eventsFromTheStreamAreApplied() async {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        world.events?.yield(.locked(true))
        #expect(await eventually { environment.reasons == [.locked] })
        environment.stop()
        #expect(environment.reasons.isEmpty)
        world.events?.yield(.displayAsleep(true))
        try? await Task.sleep(for: .milliseconds(20))
        #expect(environment.reasons.isEmpty)
    }

    @Test func stopClearsAndStartReadsAgain() {
        let world = World()
        let environment = Self.make(world)
        environment.start()
        environment.handle(.locked(true))
        environment.stop()
        #expect(environment.reasons.isEmpty)
        world.input = Self.bluetooth
        environment.start()
        #expect(environment.reasons == [.bluetoothMicrophone])
    }
}
