import Foundation

/// Which macOS permission model governs typing into other apps (design.md D4). The regime names the panes;
/// `ControlScope` decides what Halo can actually do.
public enum PermissionRegime: String, Sendable, Codable, CaseIterable {
    /// macOS 26.x: the Accessibility list.
    case accessibility
    /// macOS 27.0 to 27.2: the Device Control and Data Access list.
    case deviceControl
    /// macOS 27.3 and later: System & App Protection Override, with per-app grants.
    case protectionOverride

    public init(osVersion: OperatingSystemVersion) {
        switch (osVersion.majorVersion, osVersion.minorVersion) {
        case (...26, _): self = .accessibility
        case (27, ...2): self = .deviceControl
        default: self = .protectionOverride
        }
    }

    /// The regime of the running system.
    public static var current: PermissionRegime {
        PermissionRegime(osVersion: ProcessInfo.processInfo.operatingSystemVersion)
    }

    /// The name of the System Settings list that grants typing into other apps.
    public var typingListName: String {
        switch self {
        case .accessibility: "Accessibility"
        case .deviceControl: "Device Control and Data Access"
        case .protectionOverride: "System & App Protection Override"
        }
    }

    /// The code written to the log and the Diagnostics report.
    public var logCode: String { rawValue }
}
