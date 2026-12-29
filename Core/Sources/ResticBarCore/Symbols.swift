/// The names of the system symbols in the menu and the windows. The icon in the menu bar is drawn by the app itself.
public enum Symbols {
    public static let warning = "exclamationmark.triangle"
    public static let information = "info.circle"
    public static let good = "checkmark.circle"
    /// The panes of the settings window.
    public static let general = "gearshape"
    public static let backups = "externaldrive"
    public static let services = "bell"
    /// Beside a password: shows it, or hides it again.
    public static let show = "eye"
    public static let hide = "eye.slash"
    public static let all = [warning, information, good, general, backups, services, show, hide]
}
