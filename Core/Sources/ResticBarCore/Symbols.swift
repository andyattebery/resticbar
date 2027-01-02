/// The names of the system symbols in the menu and the windows. The icon in the menu bar is drawn by the app itself.
public enum Symbols {
    public static let warning = "exclamationmark.triangle"
    public static let information = "info.circle"
    public static let good = "checkmark.circle"
    /// The panes of the settings window.
    public static let general = "gearshape"
    public static let backups = "externaldrive"
    public static let notifications = "bell"
    /// Beside a password: shows it, or hides it again.
    public static let show = "eye"
    public static let hide = "eye.slash"
    /// "Exclude", in the toolbar of the window with the files that couldn't be read.
    public static let exclude = "minus.circle"
    /// The window with the backups: its toolbar's buttons. "Show in Finder" is the folder, here and wherever else it is.
    public static let folder = "folder"
    public static let back = "chevron.left"
    public static let forward = "chevron.right"
    public static let restore = "clock.arrow.circlepath"
    /// "Dismiss" alone: what is sent away goes from the window. Nothing else has this sign, so stopping has another.
    public static let dismiss = "xmark"
    /// "Cancel Restore": in the toolbar, which draws a button around it, and with a circle of its own in the sidebar.
    public static let stop = "stop.fill"
    public static let stopInACircle = "stop.circle"
    /// "Resume Restore": going on with a restore that didn't finish, as Safari's downloads have it.
    public static let finish = "arrow.clockwise"
    /// A calendar's page with the day of the month on it, for a day in the sidebar: 1 to 31. Any other day gets the plain page.
    public static func calendar(day: Int) -> String { (1...31).contains(day) ? "\(day).calendar" : "calendar" }
    public static let all = [warning, information, good, general, backups, notifications, show, hide, exclude, folder, back, forward, restore, dismiss, stop, stopInACircle, finish] + (0...31).map { calendar(day: $0) }
}
