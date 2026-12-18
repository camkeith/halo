import AVFoundation
import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import IOKit.hidsystem

/// The checks that run on every health poll (design.md D11). Each is a main-actor closure, so tests pass fakes
/// and the app passes `live`. None of them requests anything.
public struct PermissionProbes: Sendable {
    public var microphone: @MainActor () -> MicrophoneAccess
    public var inputDevice: @MainActor () -> InputDevice?
    /// `ControlPermission.processTrusted()`.
    public var accessibilityTrusted: @MainActor () -> Bool
    /// The 27.3 all-applications trust check; nil before 27.3.
    public var allAppsTrusted: @MainActor () -> Bool?
    /// `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` is granted.
    public var listenAccess: @MainActor () -> Bool
    /// `CGPreflightListenEventAccess()`.
    public var listenPreflight: @MainActor () -> Bool
    /// `CGPreflightPostEventAccess()`; macOS keeps its launch-time answer.
    public var postPreflight: @MainActor () -> Bool
    /// `AppleFnUsageType` in `com.apple.HIToolbox`, nil when absent.
    public var fnUsage: @MainActor () -> Int?
    /// `IsSecureEventInputEnabled()`.
    public var secureInput: @MainActor () -> Bool
    public var pasteboard: @MainActor () -> PasteboardAccess
    /// The localized name of the app holding Secure Input, nil when unknown (add-dictation D13).
    public var secureInputHolder: @MainActor () -> String?

    public init(
        microphone: @escaping @MainActor () -> MicrophoneAccess,
        inputDevice: @escaping @MainActor () -> InputDevice?,
        accessibilityTrusted: @escaping @MainActor () -> Bool,
        allAppsTrusted: @escaping @MainActor () -> Bool?,
        listenAccess: @escaping @MainActor () -> Bool,
        listenPreflight: @escaping @MainActor () -> Bool,
        postPreflight: @escaping @MainActor () -> Bool,
        fnUsage: @escaping @MainActor () -> Int?,
        secureInput: @escaping @MainActor () -> Bool,
        pasteboard: @escaping @MainActor () -> PasteboardAccess,
        secureInputHolder: @escaping @MainActor () -> String? = { nil }
    ) {
        self.microphone = microphone
        self.inputDevice = inputDevice
        self.accessibilityTrusted = accessibilityTrusted
        self.allAppsTrusted = allAppsTrusted
        self.listenAccess = listenAccess
        self.listenPreflight = listenPreflight
        self.postPreflight = postPreflight
        self.fnUsage = fnUsage
        self.secureInput = secureInput
        self.pasteboard = pasteboard
        self.secureInputHolder = secureInputHolder
    }

    /// Undocumented, so the store edition never reads it and treats the Globe key as unknown (D10).
    @MainActor private static func liveFnUsage() -> Int? {
        #if HALO_APP_STORE
            nil
        #else
            let domain = "com.apple.HIToolbox" as CFString
            // Without the synchronize, a change made in System Settings is not seen until relaunch (D5).
            CFPreferencesAppSynchronize(domain)
            return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int
        #endif
    }

    @MainActor private static func liveSecureInputHolder() -> String? {
        #if HALO_APP_STORE
            nil
        #else
            SecureInputHolder.currentAppName()
        #endif
    }

    /// The system calls.
    public static let live = PermissionProbes(
        microphone: { MicrophoneAccess(AVCaptureDevice.authorizationStatus(for: .audio)) },
        inputDevice: { InputDevice.current() },
        accessibilityTrusted: { ControlPermission.processTrusted() },
        allAppsTrusted: { ControlPermission.allAppsTrusted() },
        listenAccess: { IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted },
        listenPreflight: { CGPreflightListenEventAccess() },
        postPreflight: { CGPreflightPostEventAccess() },
        fnUsage: { liveFnUsage() },
        secureInput: { IsSecureEventInputEnabled() },
        pasteboard: { PasteboardAccess(NSPasteboard.general.accessBehavior) },
        secureInputHolder: { liveSecureInputHolder() }
    )
}
