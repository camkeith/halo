import Foundation

/// Where model files live (add-model-store design.md D3). Nothing here creates a directory.
public enum ModelStoreLocation {
    /// The store root, the same in the app, both services, Debug and Release.
    ///
    /// The only place the root is spelled. Interim until `add-local-store` moves it to the app group container.
    public static func defaultRoot() -> URL {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return
            applicationSupport
            .appending(path: HaloLog.subsystem, directoryHint: .isDirectory)
            .appending(path: "Models", directoryHint: .isDirectory)
    }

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
