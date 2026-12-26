import ResticBarCore
import ServiceManagement

/// Whether the menu bar item opens at login, kept as the settings say.
final class LoginItem {
    private var lastNote: String?

    /// Registers or unregisters the app, and returns a line for the menu if that failed.
    /// It asks macOS, so it isn't for the main thread.
    func apply(openAtLogin: Bool) -> String? {
        let service = SMAppService.mainApp
        var note: String?
        do {
            switch (openAtLogin, service.status) {
            case (true, .notRegistered), (true, .notFound):
                try service.register()
                AppLog.note("open at login: registered, status \(LoginItem.name(service.status))")
            case (false, .enabled), (false, .requiresApproval):
                try service.unregister()
                AppLog.note("open at login: unregistered, status \(LoginItem.name(service.status))")
            default:
                // As the settings say already. Or the settings say yes and the owner switched it off in
                // System Settings: their switch stands, and nothing registers it again.
                break
            }
        } catch {
            note = "ResticBar couldn't be set to open at login: \(error.localizedDescription)"
            if note != lastNote {
                AppLog.note("open at login: failed, \(error)")
            }
        }
        lastNote = note
        return note
    }

    private static func name(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown"
        }
    }
}
