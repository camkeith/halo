import Foundation

#if HALO_APP_STORE
    import Security
#endif

/// Where model files live (add-model-store design.md D3). Nothing here creates a directory.
public enum ModelStoreLocation {
    /// The store root, the same in the app, both services, Debug and Release.
    ///
    /// The only place the root is spelled. Interim until `add-local-store` moves it to the app group container.
    /// The sandboxed store edition already uses the group container, which is the only folder its three processes share.
    public static func defaultRoot() -> URL {
        #if HALO_APP_STORE
            return root(groupContainer: signedGroupContainer())
        #else
            let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return
                applicationSupport
                .appending(path: HaloLog.subsystem, directoryHint: .isDirectory)
                .appending(path: "Models", directoryHint: .isDirectory)
        #endif
    }

    /// `<group container>/Models`. Without a container the root is a folder nobody can create, so every model reads as
    /// missing and no process falls back to a private copy (add-macos-testflight D2).
    static func root(groupContainer: URL?) -> URL {
        (groupContainer ?? URL(filePath: "/var/empty", directoryHint: .isDirectory))
            .appending(path: "Models", directoryHint: .isDirectory)
    }

    #if HALO_APP_STORE
        /// The container of the one app group in this process's signature. Reading the entitlement keeps the group id
        /// in one place, the `HALO_APP_GROUP` build setting.
        private static func signedGroupContainer() -> URL? {
            let key = "com.apple.security.application-groups" as CFString
            guard let task = SecTaskCreateFromSelf(nil),
                let group = (SecTaskCopyValueForEntitlement(task, key, nil) as? [String])?.first,
                let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
                (try? container.checkResourceIsReachable()) == true
            else {
                HaloLog.app.error("model group container unavailable")
                return nil
            }
            return container
        }
    #endif

    /// `<root>/<org>/<name>@<revision>`: a complete, verified install, never modified in place.
    public static func installDirectory(for spec: ModelSpec, root: URL) -> URL {
        root.appending(path: spec.org, directoryHint: .isDirectory)
            .appending(path: "\(spec.name)@\(spec.revision)", directoryHint: .isDirectory)
    }

    /// `<root>/.staging/<org>/<name>@<revision>`: files of an install in progress.
    public static func stagingDirectory(for spec: ModelSpec, root: URL) -> URL {
        installDirectory(for: spec, root: root.appending(path: ".staging", directoryHint: .isDirectory))
    }

    /// `<root>/.stamps/<org>/<name>@<revision>.json`: the model's `VerifiedStamp`, outside its install directory.
    public static func stampFile(for spec: ModelSpec, root: URL) -> URL {
        root.appending(path: ".stamps", directoryHint: .isDirectory)
            .appending(path: spec.org, directoryHint: .isDirectory)
            .appending(path: "\(spec.name)@\(spec.revision).json", directoryHint: .notDirectory)
    }

    /// `<root>/.hub`: the swift-huggingface cache that holds partial downloads for resume.
    public static func hubCacheDirectory(root: URL) -> URL {
        root.appending(path: ".hub", directoryHint: .isDirectory)
    }
}
