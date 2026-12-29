import Foundation

/// Where the app's files and settings are on the Mac. The files hang off the user's home folder.
public struct Locations {
    public static let bundleIdentifier = "io.github.andyattebery.resticbar"
    public static let jobLabelPrefix = "io.github.andyattebery.resticbar.backup."

    public let home: URL
    /// Where the settings are.
    let preferences: PreferenceStore
    /// The folder whose listing shows whether the process has Full Disk Access.
    public var protectedFolder: URL

    /// This Mac's own: the user's home folder and the app's real preferences.
    public init() {
        self.init(home: FileManager.default.homeDirectoryForCurrentUser, preferences: AppPreferences())
    }

    /// For a test: a temporary folder, and a stand-in for the preferences. Neither can be left out, or a test could reach
    /// the real settings by forgetting one.
    init(home: URL, preferences: PreferenceStore) {
        self.home = home
        self.preferences = preferences
        self.protectedFolder = home.appendingPathComponent("Library/Safari", isDirectory: true)
    }

    public var supportFolder: URL { home.appendingPathComponent("Library/Application Support/ResticBar", isDirectory: true) }
    public var stateFolder: URL { supportFolder.appendingPathComponent("state", isDirectory: true) }
    public var logFolder: URL { home.appendingPathComponent("Library/Logs/ResticBar", isDirectory: true) }
    public var logFile: URL { logFolder.appendingPathComponent("resticbar.log") }
    public var launchAgentsFolder: URL { home.appendingPathComponent("Library/LaunchAgents", isDirectory: true) }

    public func launchdLog(forSet name: String) -> URL { logFolder.appendingPathComponent("launchd-\(name).log") }
    public func jobFile(forSet name: String) -> URL { launchAgentsFolder.appendingPathComponent(Locations.label(forSet: name) + ".plist") }
    /// The list of what is left out that a set gets when it is added in the app.
    public func listFile(forSet name: String) -> URL { supportFolder.appendingPathComponent("excluded-" + name) }
    public static func label(forSet name: String) -> String { jobLabelPrefix + name }

    /// "~" and "~/…" become the home folder. Anything else stays as it is.
    public func expand(_ path: String) -> String {
        if path == "~" { return home.path }
        if path.hasPrefix("~/") { return home.path + String(path.dropFirst(1)) }
        return path
    }

    /// The other way round: a path in the home folder begins with "~".
    public func shorten(_ path: String) -> String {
        if path == home.path { return "~" }
        return path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
    }
}
