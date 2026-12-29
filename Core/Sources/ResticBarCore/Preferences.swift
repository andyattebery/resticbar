import Foundation

/// Where the settings are. A test passes a stand-in.
public protocol PreferenceStore {
    /// The values of those of these keys that are there.
    func read(_ keys: [String]) -> [String: Any]
    /// Saves these values and removes those keys, in one call. False if macOS didn't take it.
    func write(_ values: [String: Any], removing keys: [String]) -> Bool
}

/// The app's own preferences. Both programs name them by the app's identifier: `UserDefaults(suiteName:)` refuses the
/// identifier of the app itself. Only the owner's own values count, none of all apps' and none from a command line.
public struct AppPreferences: PreferenceStore {
    private var app: CFString { Locations.bundleIdentifier as CFString }

    public init() {}

    public func read(_ keys: [String]) -> [String: Any] {
        // What another program has saved meanwhile.
        _ = CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyMultiple(keys as CFArray, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String: Any] ?? [:]
    }

    public func write(_ values: [String: Any], removing keys: [String]) -> Bool {
        CFPreferencesSetMultiple(values as CFDictionary, keys as CFArray, app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesSynchronize(app, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
}
