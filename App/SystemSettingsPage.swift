import AppKit
import ResticBarCore
import ServiceManagement

extension MenuState.Detail.Page {
    /// Opens the page in System Settings. Apple documents the first one; the other two are addresses that System
    /// Settings understands.
    func open() {
        switch self {
        case .backgroundActivity:
            SMAppService.openSystemSettingsLoginItems()
        case .fullDiskAccess:
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        case .notifications:
            open("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        }
        AppLog.note("System Settings opened: \(rawValue)")
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}
