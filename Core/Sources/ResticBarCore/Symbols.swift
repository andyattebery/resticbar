/// The names of the system symbols the menu bar item uses.
public enum Symbols {
    public static let warning = "exclamationmark.triangle"

    public static func name(for icon: MenuState.Icon) -> String {
        switch icon {
        case .idle: return "externaldrive"
        case .backingUp: return "arrow.triangle.2.circlepath"
        case .problem: return "externaldrive.badge.exclamationmark"
        case .paused: return "pause.circle"
        }
    }
}
