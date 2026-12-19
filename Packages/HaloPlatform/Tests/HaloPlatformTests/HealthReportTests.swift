import AppKit
import Foundation
import HaloPlatform
import Testing

@MainActor
struct HealthReportTests {
    private func probes(
        trusted: Bool = true, allApps: Bool? = nil, listen: Bool = false, fnUsage: Int? = nil,
        secureInput: Bool = false, holder: String? = nil
    ) -> PermissionProbes {
        PermissionProbes(
            microphone: { .granted },
            inputDevice: { InputDevice(name: "Test Mic", uid: "TestMic", transport: .wired) },
            accessibilityTrusted: { trusted },
            allAppsTrusted: { allApps },
            listenAccess: { listen },
            listenPreflight: { false },
            postPreflight: { false },
            fnUsage: { fnUsage },
            secureInput: { secureInput },
            pasteboard: { .default },
            secureInputHolder: { holder }
        )
    }

    private func facts(_ major: Int, _ minor: Int, _ patch: Int = 0) -> SystemFacts {
        SystemFacts(
            osVersion: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch),
            signature: .certificate)
    }

    @Test func accessibilityCoversListeningBefore27Point3() {
        let report = HealthReport.check(probes(), facts: facts(26, 1))
        #expect(report.regime == .accessibility)
        #expect(report.scope == .full)
        #expect(!report.inputMonitoring)
        #expect(report.hotkeyReady)
    }

    @Test func protectionOverrideNeedsInputMonitoring() {
        let report = HealthReport.check(probes(allApps: true), facts: facts(27, 3))
        #expect(report.regime == .protectionOverride)
        #expect(report.scope == .full)
        #expect(!report.hotkeyReady)
        #expect(HealthReport.check(probes(allApps: true, listen: true), facts: facts(27, 3)).hotkeyReady)
    }

    @Test func chosenAppsScopeFromTheAllAppsProbe() {
        #expect(HealthReport.check(probes(allApps: false), facts: facts(27, 3)).scope == .chosenAppsOnly)
        #expect(HealthReport.check(probes(trusted: false, allApps: true), facts: facts(27, 3)).scope == .notGranted)
    }

    @Test func notGrantedTypingNeedsInputMonitoringBefore27Point3() {
        #expect(!HealthReport.check(probes(trusted: false), facts: facts(26, 1)).hotkeyReady)
        #expect(HealthReport.check(probes(trusted: false, listen: true), facts: facts(26, 1)).hotkeyReady)
    }

    @Test func globeActions() {
        #expect(GlobeKeyAction(fnUsageType: 0) == .doNothing)
        #expect(GlobeKeyAction(fnUsageType: 1) == .changeInputSource)
        #expect(GlobeKeyAction(fnUsageType: 2) == .emojiAndSymbols)
        #expect(GlobeKeyAction(fnUsageType: 3) == .startDictation)
        #expect(GlobeKeyAction(fnUsageType: nil, isAppStore: false) == .systemDefault)
        #expect(GlobeKeyAction(fnUsageType: nil, isAppStore: true) == .notRead)
        #expect(GlobeKeyAction(fnUsageType: 9) == .systemDefault)
        #expect(HealthReport.check(probes(fnUsage: 2), facts: facts(26, 1)).globe == .emojiAndSymbols)
    }

    @Test func clipboardMapping() {
        #expect(PasteboardAccess(.alwaysAllow) == .alwaysAllow)
        #expect(PasteboardAccess(.ask) == .ask)
        #expect(PasteboardAccess(.alwaysDeny) == .alwaysDeny)
        #expect(PasteboardAccess(.default) == .default)
    }

    @Test func logLineHasCodesOnly() {
        let line = HealthReport.check(probes(), facts: facts(26, 1)).logLine
        #expect(
            line
                == "health regime=accessibility mic=granted typing=full hotkey=ready globe=systemDefault"
                + " secureInput=off clipboard=default signature=certificate")
        #expect(!line.contains("/"))
        #expect(!line.contains("Test Mic"))
    }

    @Test func secureInputNamesTheHolder() {
        let on = HealthReport.check(probes(secureInput: true, holder: "Safari"), facts: facts(26, 1))
        #expect(on.secureInput)
        #expect(on.secureInputApp == "Safari")
        // The holder is not logged: the line keeps its codes only.
        #expect(on.logLine.contains("secureInput=on"))
        #expect(!on.logLine.contains("Safari"))
        #expect(HealthReport.check(probes(secureInput: true), facts: facts(26, 1)).secureInputApp == nil)
        // Off: the holder probe is not consulted.
        #expect(HealthReport.check(probes(holder: "Safari"), facts: facts(26, 1)).secureInputApp == nil)
    }

    @Test func factsAreTheValuePassedIn() {
        // The running Mac is not 27.2.1 and the signature is not read: the report reflects the value alone.
        let given = SystemFacts(
            osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1), signature: .adHoc)
        let report = HealthReport.check(probes(), facts: given)
        #expect(report.osVersion == "27.2.1")
        #expect(report.regime == .deviceControl)
        #expect(report.signature == .adHoc)
        #expect(report.logLine.hasSuffix("signature=adHoc"))
    }

    @Test func reportRoundTripsThroughJSON() throws {
        let report = HealthReport.check(probes(), facts: facts(26, 1))
        let decoded = try JSONDecoder().decode(HealthReport.self, from: JSONEncoder().encode(report))
        #expect(decoded == report)
    }
}
