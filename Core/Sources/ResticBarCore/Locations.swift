import Foundation

/// Where the app's files are on the Mac. Everything hangs off the user's home folder,
/// so a test passes a temporary folder in its place.
public struct Locations {
    public static let bundleIdentifier = "io.github.andyattebery.resticbar"
    public static let jobLabelPrefix = "io.github.andyattebery.resticbar.backup."

    public let home: URL
    /// The folder whose listing shows whether the process has Full Disk Access.
    public var protectedFolder: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        self.protectedFolder = home.appendingPathComponent("Library/Safari", isDirectory: true)
    }

    public var supportFolder: URL { home.appendingPathComponent("Library/Application Support/ResticBar", isDirectory: true) }
    public var settingsFile: URL { supportFolder.appendingPathComponent("settings.json") }
    public var stateFolder: URL { supportFolder.appendingPathComponent("state", isDirectory: true) }
    public var logFolder: URL { home.appendingPathComponent("Library/Logs/ResticBar", isDirectory: true) }
    public var logFile: URL { logFolder.appendingPathComponent("resticbar.log") }
    public var launchAgentsFolder: URL { home.appendingPathComponent("Library/LaunchAgents", isDirectory: true) }

    public func launchdLog(forSet name: String) -> URL { logFolder.appendingPathComponent("launchd-\(name).log") }
    public func jobFile(forSet name: String) -> URL { launchAgentsFolder.appendingPathComponent(Locations.label(forSet: name) + ".plist") }
    public static func label(forSet name: String) -> String { jobLabelPrefix + name }

    /// "~" and "~/…" become the home folder. Anything else stays as it is.
    public func expand(_ path: String) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.path + String(path.dropFirst(1)) }
        return path
    }
}
