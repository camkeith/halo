/// Copy for the first-contact disclosure, the Check for Updates menu item and the Settings rows (add-release-pipeline
/// D6, OD7 defaults), in one place so the alert, menu and pane say the same thing. Counsel approves the final wording
/// (OD4, OD7).
public enum UpdateCopy {
    public static let disclosureTitle = "Check for Halo updates?"
    public static let disclosureBody =
        "Halo can check GitHub once a day for a new version. Each check sends your IP address and Halo's version "
        + "to GitHub. Halo never installs an update without asking you, and it sends nothing while Offline is on."
    public static let checkAutomatically = "Check Automatically"
    public static let turnOff = "Turn Off"
    public static let settingsTitle = "Updates"
    public static let toggleTitle = "Check for updates automatically"
    public static let checkNowTitle = "Check Now"
    public static let menuTitle = "Check for Updates…"
    public static let destinationLine = "Update checks contact github.com."
    public static let offlineLine = "Offline is on. Turn it off in Privacy to check for updates."
}
