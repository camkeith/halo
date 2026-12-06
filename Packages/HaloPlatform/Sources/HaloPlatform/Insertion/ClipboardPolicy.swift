import Foundation

/// Whether Halo may snapshot and restore the user's clipboard around a paste (add-dictation
/// design.md D8, paste step 1). From macOS 27 a programmatic clipboard read may alert unless the
/// user chose Allow, so Halo then leaves the transcript on the clipboard (`restore=skippedPolicy`).
public enum ClipboardPolicy {
    /// Pure: on macOS 26.x always; on 27.0 and later only when the access behavior is `.alwaysAllow`.
    public static func mayRestore(osVersion: OperatingSystemVersion, accessBehavior: PasteboardAccess) -> Bool {
        osVersion.majorVersion < 27 || accessBehavior == .alwaysAllow
    }
}
