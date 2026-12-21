import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// Auditor's attack tests for Always-on's environment (add-always-on 3.4) and the hub's standing role (3.1, 3.2).
@MainActor @Suite struct AlwaysOnEnvironmentAttackTests {
    typealias E = AlwaysOnEnvironmentTests

    /// Lock, then sleep, then wake: the wake must not lift the lock.
    @Test func aWakeIntoTheLockScreenStaysPaused() {
        let environment = E.make(E.World())
        environment.start()
        environment.handle(.locked(true))
        environment.handle(.displayAsleep(true))
        environment.handle(.asleep(true))
        environment.handle(.asleep(false))
        environment.handle(.displayAsleep(false))
        #expect(environment.reasons == [.locked])
        environment.handle(.locked(false))
        #expect(environment.reasons.isEmpty)
    }

    /// Fast user switching: another user's lock and unlock never clear the inactive session.
    @Test func anotherUsersUnlockKeepsUsPaused() {
        let environment = E.make(E.World())
        environment.start()
        environment.handle(.sessionActive(false))
        environment.handle(.locked(true))
        environment.handle(.locked(false))
        #expect(environment.reasons == [.sessionInactive])
        environment.handle(.activated)
        #expect(environment.reasons == [.sessionInactive])
    }

    /// Off while locked clears every reason; the next start assumes unlocked (documents the assumption).
    @Test func startAssumesUnlockedAwakeAndActive() {
        let environment = E.make(E.World())
        environment.start()
        environment.handle(.locked(true))
        environment.handle(.sessionActive(false))
        environment.stop()
        environment.start()
        #expect(environment.reasons.isEmpty)
    }

    /// A switch to a Bluetooth input that no system notification announces (Halo's own picker) is not seen.
    @Test func aBluetoothChoiceWithoutANotificationIsNotSeen() {
        let world = E.World()
        let environment = E.make(world)
        environment.start()
        world.input = E.bluetooth
        environment.poll()
        #expect(environment.reasons.isEmpty)
        environment.handle(.devicesChanged)
        #expect(environment.reasons == [.bluetoothMicrophone])
    }

    // MARK: Hub

    /// A wake restarts the input for a standing client that still demands it, before anyone checks the lock: the
    /// controller must drop its demand at sleep.
    @Test func aWakeRestartsTheStandingDemandByItself() async throws {
        let rig = HubRig()
        let standing = rig.hub.client(role: .standing)
        try standing.start()
        _ = standing.beginTimedRecording()
        await rig.step(3)
        rig.hub.systemWillSleep()
        #expect(!rig.input.isRunning)
        rig.hub.systemDidWake()
        #expect(rig.input.isRunning)
        standing.stop()
    }

    /// A standard reader (the Settings meter) still holds a device change while Always-on records beside it.
    @Test func aMeterReaderStillHoldsADeviceChangeBesideAStandingOne() async throws {
        let rig = HubRig()
        let dictation = rig.hub.client(role: .dictation)
        let meter = rig.hub.client()
        let standing = rig.hub.client(role: .standing)
        dictation.select(deviceUID: "A")
        try standing.start()
        _ = standing.beginTimedRecording()
        try meter.start()
        _ = meter.beginRecording()
        dictation.select(deviceUID: "B")
        await rig.step(3)
        #expect(rig.input.builds == [1])
        meter.stop()
        await rig.step(1)
        #expect(rig.input.builds == [1, 2])
        standing.stop()
    }

    /// Dropping the hub while only Always-on runs puts the sleep value back.
    @Test func aReleasedHubGivesTheSleepValueBack() async throws {
        let calls = Locked<[Bool]>([])
        do {
            let input = SyntheticInput(sampleRate: HubRig.rate)
            let hub = CaptureHub(
                input: input, timing: .test, devices: HubRig.devices, sleepingAllowed: { calls.append($0) })
            let standing = hub.client(role: .standing)
            try standing.start()
            await hub.settle()
            #expect(calls.value == [true])
            standing.stop()
            await hub.settle()
        }
        #expect(calls.value.last == false)
    }
}
