/// The Bring in Apple Notes copy (D9). Both routes are local work the owner does in another app, so Halo names no
/// address and dispatches nothing: the vault has no outbound action, and one that is added consults the shared
/// Offline policy (`ModelEgressPolicy`) first (D1, O7). Keeping the copy here as a value lets
/// `VaultOutboundPolicyTests` check that it stays local text.
enum VaultAppleNotesHelp {
    static let title = "Bring in Apple Notes"

    static let body = """
        For one note, open it in Apple Notes and choose File › Export as Markdown. Save the note and any adjacent \
        attachment folder together. Import their parent folder in Halo.

        For a bulk conversion, install the Importer plugin in Obsidian and choose Apple Notes in the plugin. After \
        conversion, choose the resulting Obsidian vault in Halo.
        """

    static let doneButton = "Done"
}
