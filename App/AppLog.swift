import os
import ResticBarCore

/// What the menu bar item does, in macOS's own log: `log show --predicate 'subsystem == "<the app's identifier>"'`.
/// It keeps no log file of its own.
enum AppLog {
    private static let logger = Logger(subsystem: Locations.bundleIdentifier, category: "app")

    static func note(_ text: String) {
        logger.notice("\(text, privacy: .public)")
    }
}
