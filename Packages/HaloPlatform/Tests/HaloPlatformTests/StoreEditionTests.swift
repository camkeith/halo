import CoreGraphics
import Foundation
import HaloCore
import Testing

@testable import HaloPlatform

/// The store edition's paste (add-macos-testflight D3): copy first, then one Command-V if the gate allows it. The gate
/// is a value, so the direct edition's test run covers the route too.
@MainActor
@Suite struct StoreEditionPasteTests {
    private static let text = "Halo check: café 🚀."
    private let world = World()

    private func inserter(
        scope: ControlScope = .full, pasteKey: CGKeyCode? = 9, gate: @escaping @MainActor (pid_t) -> Bool
    ) -> TextInserter {
        TextInserter(
            accessibility: world, pasteboard: FakePasteboard(world: world),
            snapshotter: FakeSnapshotter(world: world), poster: world.makePoster(), clock: world.clock,
            scope: { scope }, trusted: { _ in true }, pasteKey: { pasteKey }, inputMode: { true }, pasteGate: gate)
    }

    private func target(_ appClass: AppClass = .other) -> InsertionTarget {
        var target = fakeTarget(appClass)
        target.focus = .unreadable
        return target
    }

    @Test func pastesOnceAndLeavesTheWordsOnTheClipboard() async {
        let target = target()
        var asked: [pid_t] = []
        let writer = inserter {
            asked.append($0)
            return true
        }
        let result = await writer.insert(Self.text, into: target)
        let state = world.snapshot
        #expect(result.outcome == .inserted(.unverified))
        #expect(result.route == .paste(keyCode: 9))
        #expect(result.restore == .kept)
        #expect(asked == [target.app.pid])
        #expect(state.clip == .plain(Self.text))
        #expect(state.events.filter { $0.down && $0.keyCode == 9 }.count == 1)
        #expect(state.events.allSatisfy { $0.marker == TapFilter.marker })
        #expect(state.axWrites == 0)
    }

    /// Secure input, a revoked permission or another app in front: the words are copied and nothing is posted.
    @Test func aClosedGateCopiesWithoutPosting() async {
        let result = await inserter { _ in false }.insert(Self.text, into: target())
        #expect(result.route == .clipboardOnly(.typingOff))
        #expect(result.restore == .kept)
        #expect(world.snapshot.clip == .plain(Self.text))
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func withoutPermissionItCopies() async {
        let result = await inserter(scope: .notGranted) { _ in true }.insert(Self.text, into: target())
        #expect(result.route == .clipboardOnly(.typingOff))
        #expect(world.snapshot.clip == .plain(Self.text))
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func withoutAPasteKeyItCopiesAndNeverTypes() async {
        _ = await inserter(pasteKey: nil) { _ in true }.insert(Self.text, into: target())
        #expect(world.snapshot.clip == .plain(Self.text))
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func aCancelBeforeTheCopyTouchesNothing() async {
        let result = await inserter { _ in true }.insert(Self.text, into: target(), proceed: { false })
        #expect(result.outcome == .cancelled)
        #expect(world.snapshot.clip == .user)
        #expect(world.snapshot.events.isEmpty)
    }

    @Test func terminalTextIsShaped() async {
        let text = "echo one\necho two\n"
        _ = await inserter { _ in true }.insert(text, into: target(.terminal))
        #expect(world.snapshot.clip == .plain(TerminalText.shape(text)))
    }
}

/// What only a build with HALO_APP_STORE can show; `make test-store` runs it.
@Suite(.enabled(if: HaloEdition.isAppStore)) struct StoreEditionBuildTests {
    @Test func theTermsNeverGate() throws {
        let name = "store-terms-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(TermsAssent(defaults: defaults).acceptsCurrent)
        TermsAssent(defaults: defaults).record(in: defaults, at: Date())
        #expect(defaults.object(forKey: TermsAssent.versionKey) == nil)
    }

    @Test func onlyInputMonitoringReadiesTheHotkey() {
        for regime in PermissionRegime.allCases {
            #expect(!HealthReport.hotkeyReady(regime: regime, scope: .full, inputMonitoring: false))
            #expect(HealthReport.hotkeyReady(regime: regime, scope: .notGranted, inputMonitoring: true))
        }
    }

    @Test func theAccessibilityClientReadsNothing() async {
        let client: any AccessibilityClient = LiveAccessibilityClient()
        #expect(await client.focusedTarget(pid: 1) == .unreadable)
        #expect(ControlPermission.allAppsTrusted() == nil)
        #expect(ControlPermission.trusted(forBundleID: "com.example") == CGPreflightPostEventAccess())
    }
}
