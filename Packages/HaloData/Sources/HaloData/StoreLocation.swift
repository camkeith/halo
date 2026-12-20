import Foundation

/// The interim library root. This is not the app-group container (add-local-store D3).
public enum StoreLocation {
    /// Joins `applicationSupport/<bundleIdentifier>/HaloData.noindex`. Creates nothing.
    public static func root(applicationSupport: URL, bundleIdentifier: String) -> URL {
        applicationSupport
            .appending(path: bundleIdentifier, directoryHint: .isDirectory)
            .appending(path: "HaloData.noindex", directoryHint: .isDirectory)
    }

    /// The real root for this process. Debug and Release differ because their bundle identifiers differ.
    /// Creates nothing.
    public static func defaultRoot() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let identifier = Bundle.main.bundleIdentifier ?? "io.github.camkeith.halo"
        return root(applicationSupport: support, bundleIdentifier: identifier)
    }
}

extension LocalStore {
    /// The actual library root, including injected stores. App-owned file pickers exclude this directory.
    public nonisolated var storageRoot: URL { root }
}
