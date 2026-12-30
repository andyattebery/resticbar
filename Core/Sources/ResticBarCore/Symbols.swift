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
    /// The window with the backups: a folder and a file in the table and the path, the toolbar's buttons.
    public static let folder = "folder"
    public static let file = "doc"
    public static let back = "chevron.left"
    public static let forward = "chevron.right"
    public static let restore = "clock.arrow.circlepath"
    public static let dismiss = "xmark"
    public static let stop = "stop.circle"
    /// "Finish Restore": going on with a restore that didn't finish.
    public static let finish = "play.fill"
    /// A calendar's page with the day of the month on it, for a day in the sidebar: 1 to 31. Any other day gets the plain page.
    public static func calendar(day: Int) -> String { (1...31).contains(day) ? "\(day).calendar" : "calendar" }
    public static let all = [warning, information, good, general, backups, services, show, hide, folder, file, back, forward, restore, dismiss, stop, finish] + (0...31).map { calendar(day: $0) }
}
