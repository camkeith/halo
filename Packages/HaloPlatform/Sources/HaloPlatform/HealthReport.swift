import AVFoundation
import AppKit
import Foundation
import HaloCore
import Security

/// Microphone authorization (design.md D11).
public enum MicrophoneAccess: String, Sendable, Codable, CaseIterable {
    case granted, notDetermined, denied, restricted

    public init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .notDetermined: self = .notDetermined
        @unknown default: self = .notDetermined
        }
    }
}

/// What the Globe (Fn) key does on its own, from `AppleFnUsageType` (design.md D5, K6).
public enum GlobeKeyAction: String, Sendable, Codable, CaseIterable {
    case doNothing, changeInputSource, emojiAndSymbols, startDictation
    /// The preference is absent or holds an unknown value.
    case systemDefault
    /// The store edition does not read the preference (add-macos-testflight D10).
    case notRead

    /// The key is known to do something of its own, so Fn alone may not be enough.
    public var acts: Bool { self != .doNothing && self != .notRead }

    public init(fnUsageType: Int?, isAppStore: Bool = HaloEdition.isAppStore) {
        switch fnUsageType {
        case nil where isAppStore: self = .notRead
        case 0: self = .doNothing
        case 1: self = .changeInputSource
        case 2: self = .emojiAndSymbols
        case 3: self = .startDictation
        default: self = .systemDefault
        }
    }
}

/// `NSPasteboard.general.accessBehavior`, the user's choice for programmatic clipboard reads.
public enum PasteboardAccess: String, Sendable, Codable, CaseIterable {
    case alwaysAllow, ask, alwaysDeny, `default`

    public init(_ behavior: NSPasteboard.AccessBehavior) {
        switch behavior {
        case .alwaysAllow: self = .alwaysAllow
        case .ask: self = .ask
        case .alwaysDeny: self = .alwaysDeny
        case .default: self = .default
        @unknown default: self = .default
        }
    }
}

/// Whether this copy is signed with a certificate (TCC grants survive rebuilds) or ad hoc (they do not).
public enum SignatureKind: String, Sendable, Codable, CaseIterable {
    case certificate, adHoc
}

/// The facts that cannot change in a running process, read once (design.md D11).
public struct SystemFacts: Sendable, Equatable, Codable {
    /// For example "26.1" or "27.2.1".
    public var osVersion: String
    public var regime: PermissionRegime
    public var signature: SignatureKind

    public init(osVersion: OperatingSystemVersion, signature: SignatureKind) {
        let patch = osVersion.patchVersion > 0 ? ".\(osVersion.patchVersion)" : ""
        self.osVersion = "\(osVersion.majorVersion).\(osVersion.minorVersion)\(patch)"
        self.regime = PermissionRegime(osVersion: osVersion)
        self.signature = signature
    }

    /// Reads the running system and this process's signature. Call it once per process.
    public static func read() -> SystemFacts {
        SystemFacts(osVersion: ProcessInfo.processInfo.operatingSystemVersion, signature: readSignature())
    }

    private static func readSignature() -> SignatureKind {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return .adHoc }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return .adHoc }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess,
            let information = information as? [String: Any],
            let certificates = information[kSecCodeInfoCertificates as String] as? [Any]
        else { return .adHoc }
        return certificates.isEmpty ? .adHoc : .certificate
    }
}

/// One answer for onboarding, Diagnostics, the status item and the launch log (design.md D11).
public struct HealthReport: Sendable, Equatable, Codable {
    public var osVersion: String
    public var regime: PermissionRegime
    public var microphone: MicrophoneAccess
    public var inputDevice: InputDevice?
    public var scope: ControlScope
    /// Input Monitoring: `IOHIDCheckAccess` granted or `CGPreflightListenEventAccess()` true.
    public var inputMonitoring: Bool
    /// Whether holding Fn in other apps can be noticed (D5 rule, `hotkeyReady(regime:scope:inputMonitoring:)`).
    public var hotkeyReady: Bool
    /// Launch-cached by macOS, so information only.
    public var postEventPreflight: Bool
    public var globe: GlobeKeyAction
    public var secureInput: Bool
    /// The app holding Secure Input while it is on, nil when off or unknown (add-dictation D13). Never logged.
    public var secureInputApp: String?
    public var clipboard: PasteboardAccess
    public var signature: SignatureKind

    /// Fn listening is ready with Input Monitoring, or before 27.3 also with full typing trust (D5).
    /// In the store edition the typing answer covers only Command-V, so Input Monitoring alone counts.
    public static func hotkeyReady(regime: PermissionRegime, scope: ControlScope, inputMonitoring: Bool) -> Bool {
        inputMonitoring || (!HaloEdition.isAppStore && regime != .protectionOverride && scope == .full)
    }

    /// Runs the probes once; the facts are a value read earlier.
    @MainActor public static func check(_ probes: PermissionProbes, facts: SystemFacts) -> HealthReport {
        let trusted = probes.accessibilityTrusted()
        let scope = ControlPermission.scope(trusted: trusted, allAppsTrusted: trusted ? probes.allAppsTrusted() : nil)
        let inputMonitoring = probes.listenAccess() || probes.listenPreflight()
        let secureInput = probes.secureInput()
        return HealthReport(
            osVersion: facts.osVersion,
            regime: facts.regime,
            microphone: probes.microphone(),
            inputDevice: probes.inputDevice(),
            scope: scope,
            inputMonitoring: inputMonitoring,
            hotkeyReady: hotkeyReady(regime: facts.regime, scope: scope, inputMonitoring: inputMonitoring),
            postEventPreflight: probes.postPreflight(),
            globe: GlobeKeyAction(fnUsageType: probes.fnUsage()),
            secureInput: secureInput,
            secureInputApp: secureInput ? probes.secureInputHolder() : nil,
            clipboard: probes.pasteboard(),
            signature: facts.signature
        )
    }

    /// The launch log line: public codes only, no device name, path or bundle id (D11, D16).
    public var logLine: String {
        "health regime=\(regime.logCode) mic=\(microphone.rawValue) typing=\(scope.rawValue)"
            + " hotkey=\(hotkeyReady ? "ready" : "off") globe=\(globe.rawValue)"
            + " secureInput=\(secureInput ? "on" : "off") clipboard=\(clipboard.rawValue)"
            + " signature=\(signature.rawValue)"
    }
}
