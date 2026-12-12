import Carbon.HIToolbox
import HaloPlatform
import Testing

/// Records every register and unregister; registers nothing with macOS.
@MainActor
final class FakeRegistering: HotkeyRegistering {
    private(set) var registered: Set<SessionHotkey> = []
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    private(set) var doubleRegistrations = 0
    private(set) var strayUnregistrations = 0

    func register(_ key: SessionHotkey) -> Bool {
        registerCalls += 1
        if !registered.insert(key).inserted { doubleRegistrations += 1 }
        return true
    }

    func unregister(_ key: SessionHotkey) {
        unregisterCalls += 1
        if registered.remove(key) == nil { strayUnregistrations += 1 }
    }
}

@MainActor
struct SessionKeyRegistrarTests {
    private func hotkeys(_ keys: Set<SessionKey>) -> Set<SessionHotkey> {
        Set(
            keys.map { key -> SessionHotkey in
                switch key {
                case .space: .fnSpace
                case .escape: .escape
                case .pause: KeyWorld.pauseChord
                }
            })
    }

    @Test func registeredHotkeysAreTheAppliedChords() {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        #expect(registrar.registeredHotkeys.isEmpty)
        registrar.apply([.escape, .pause])
        #expect(registrar.registeredHotkeys == [.escape, KeyWorld.pauseChord])
        #expect(registrar.registeredHotkeys == fake.registered)
        registrar.apply([.escape])
        #expect(registrar.registeredHotkeys == [.escape])
        registrar.apply([])
        #expect(registrar.registeredHotkeys.isEmpty)
    }

    @Test(arguments: HoldVariant.allCases)
    func registeredSetFollowsDesiredOverRandomEvents(variant: HoldVariant) {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        var mismatches = 0
        let world = KeyWorld(variant: variant, registrar: registrar, dropKeyUps: true) { world in
            if registrar.registered != world.desired || fake.registered != self.hotkeys(world.desired) {
                mismatches += 1
            }
        }
        world.run(steps: 10_000)
        world.releaseAllAndReconcile()
        world.endSessions()

        #expect(mismatches == 0)
        #expect(fake.doubleRegistrations == 0)
        #expect(fake.strayUnregistrations == 0)
        #expect(fake.registerCalls > 100, "the sequence registered session keys")
        #expect(world.machine.snapshot.isIdle)
        #expect(registrar.registered.isEmpty)
        #expect(fake.registered.isEmpty)
    }

    @Test func pressesMapBackToTheirKeys() {
        let registrar = SessionKeyRegistrar(FakeRegistering(), pauseChord: KeyWorld.pauseChord)
        registrar.apply([.escape, .pause])
        #expect(registrar.key(for: .escape) == .escape)
        #expect(registrar.key(for: KeyWorld.pauseChord) == .pause)
        #expect(registrar.key(for: .fnSpace) == nil)
    }

    @Test func changedPauseChordIsReplacedAtTheNextApply() {
        let fake = FakeRegistering()
        let registrar = SessionKeyRegistrar(fake, pauseChord: KeyWorld.pauseChord)
        registrar.apply([.pause])
        let other = SessionHotkey(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: UInt32(controlKey | optionKey))
        registrar.pauseChord = other
        registrar.apply([.pause])
        #expect(fake.registered == [other])
        registrar.pauseChord = nil
        registrar.apply([.pause])
        #expect(fake.registered.isEmpty)
        #expect(registrar.registered.isEmpty)
    }
}
