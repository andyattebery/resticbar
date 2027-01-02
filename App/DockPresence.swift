import AppKit

/// Shows the app in the Dock, with a menu bar, while one of its windows is open. Without a window it is only the icon
/// in the menu bar. Main thread only.
final class DockPresence {
    static let shared = DockPresence()

    /// Watches from the app's start on, so that a window counts however it was opened.
    func start() {}

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { [weak self] _ in
            // The window is still there while it says that it closes.
            DispatchQueue.main.async { self?.look() }
        }
        // A window that wasn't opened through `AppWindow`: from the Window menu, or by macOS when the app is opened again.
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: nil) { [weak self] _ in self?.look() }
    }

    /// A window is about to open. The app is made a regular one first, or its menu bar wouldn't come with the window.
    func show() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    private func look() {
        // An alert has a title bar too, and comes without the Dock.
        let open = NSApp.windows.contains { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) && $0 !== NSApp.modalWindow }
        if open {
            show()
        } else if NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
