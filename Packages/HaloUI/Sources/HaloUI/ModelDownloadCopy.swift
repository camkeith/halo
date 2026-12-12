import Foundation

/// Titles for the one download button under a model checklist. Sizes are decimal, matching the ledger.
public enum ModelDownloadCopy {
    /// Above the list while the checks still match the recommendation.
    public static let recommendationLine = "Recommended for this Mac."
    /// Above the list when `hw.memsize` cannot be read and the checks still match the fallback.
    public static let unavailableLine = "A model recommendation is unavailable on this Mac."
    public static let offlineLine = "Halo is Offline. Turn off Offline in Settings > Privacy to download."

    /// "Download 2 models (1.1 GB)", "Download 1 model (632.2 MB)", or "Select a model" when nothing is checked.
    public static func title(count: Int, bytes: Int64) -> String {
        guard count > 0 else { return "Select a model" }
        let noun = count == 1 ? "model" : "models"
        return "Download \(count) \(noun) (\(size(bytes)))"
    }

    public static func size(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
        }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000)
    }
}
