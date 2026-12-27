import Foundation

/// Everything that belongs to a particular Mac, read from settings.json.
/// Paths are stored with "~" already resolved.
public struct Settings: Equatable {
    public struct Repository: Equatable {
        public var addressFile: String
        public var passwordFile: String
        public var host: String
        public var lockWaitMinutes: Int
    }

    public struct ScheduleEntry: Equatable {
        public var minute: Int?
        public var hour: Int?
        public var day: Int?
        public var weekday: Int?
        public var month: Int?
    }

    public struct BackupSet: Equatable {
        public var name: String
        public var title: String
        public var paths: [String]
        public var excludeFiles: [String]
        public var skipCloudOnlyFiles: Bool
        public var schedule: [ScheduleEntry]
    }

    public struct Healthchecks: Equatable {
        public var url: URL
        public var apiKeyFile: String
        public var checks: [String]
    }

    public struct Matcher: Equatable {
        public var name: String
        public var value: String
        public var isRegex: Bool
        public var isEqual: Bool
    }

    public struct Grafana: Equatable {
        public var url: URL
        public var tokenFile: String
        public var matchers: [Matcher]
        public var silenceMarginMinutes: Int
    }

    public struct Pushover: Equatable {
        public var tokenFile: String
        public var userKeyFile: String
    }

    public var restic: String
    public var repository: Repository
    public var sets: [BackupSet]
    public var pauseChoicesDays: [Int]
    public var openAtLogin: Bool
    public var healthchecks: Healthchecks?
    public var grafana: Grafana?
    public var pushover: Pushover?
    /// Folders below the home folder's Library whose files count as Apple's own, besides those that are told by
    /// their name. Full paths, without a slash at the end.
    public var applesOwnFolders: [String] = []

    public func set(named name: String) -> BackupSet? {
        sets.first { $0.name == name }
    }

    /// A set's name is part of a launchd label and of file names: small letters, digits and hyphens.
    public static func isValidSetName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
}

public enum SettingsResult: Equatable {
    case ok(Settings)
    /// Everything that is wrong, one entry for each mistake. One mistake makes the whole file wrong.
    case wrong([String])
}

public enum SettingsReader {
    public static func read(locations: Locations) -> SettingsResult {
        let file = locations.settingsFile
        guard let data = FileManager.default.contents(atPath: file.path) else {
            return .wrong(["no settings file at \(file.path)"])
        }
        return read(data: data, locations: locations)
    }

    public static func read(data: Data, locations: Locations) -> SettingsResult {
        guard let json = try? JSONSerialization.jsonObject(with: data), let top = json as? [String: Any] else {
            return .wrong(["the settings file isn't a JSON object"])
        }
        var check = Checker(locations: locations)
        let settings = check.settings(top)
        if let settings, check.problems.isEmpty { return .ok(settings) }
        return .wrong(check.problems)
    }
}

/// Reads the JSON by hand, so that every mistake is found, not only the first.
private struct Checker {
    let locations: Locations
    var problems: [String] = []

    init(locations: Locations) {
        self.locations = locations
    }

    mutating func settings(_ top: [String: Any]) -> Settings? {
        unknownKeys(top, known: ["version", "restic", "repository", "sets", "pauseChoicesDays", "openAtLogin",
                                 "applesOwnFolders", "healthchecks", "grafana", "pushover"], in: "the settings")
        if let version = int(top, "version", in: "the settings"), version != 1 {
            problems.append("\"version\" is \(version), and this app reads version 1")
        }
        let restic = path(top, "restic", in: "the settings")
        if let restic, FileManager.default.fileExists(atPath: restic), !FileManager.default.isExecutableFile(atPath: restic) {
            problems.append("\"restic\" isn't a program that can be run: \(restic)")
        }
        let repository = object(top, "repository", in: "the settings").flatMap { self.repository($0) }
        var sets: [Settings.BackupSet] = []
        if let list = array(top, "sets", in: "the settings") {
            if list.isEmpty { problems.append("\"sets\" is empty") }
            for (index, entry) in list.enumerated() {
                guard let dict = entry as? [String: Any] else {
                    problems.append("set \(index + 1) isn't an object")
                    continue
                }
                if let set = backupSet(dict, index: index) { sets.append(set) }
            }
            var seen = Set<String>()
            for set in sets where !seen.insert(set.name).inserted {
                problems.append("two sets are called \"\(set.name)\"")
            }
        }
        var pauseChoices = [1, 3, 7]
        if top["pauseChoicesDays"] != nil {
            let values = (top["pauseChoicesDays"] as? [Any])?.map { asInt($0) }
            if let values, !values.isEmpty, values.allSatisfy({ (1...Pause.maxDays).contains($0 ?? 0) }) {
                pauseChoices = values.compactMap { $0 }
            } else {
                problems.append("\"pauseChoicesDays\" isn't a list of whole days, each from 1 to \(Pause.maxDays)")
            }
        }
        var openAtLogin = true
        if top["openAtLogin"] != nil {
            if let value = bool(top, "openAtLogin", in: "the settings") { openAtLogin = value }
        }
        var applesOwnFolders: [String] = []
        if let value = top["applesOwnFolders"] {
            if let list = value as? [Any], list.allSatisfy({ $0 is String }) {
                for case let text as String in list {
                    if let folder = applesOwnFolder(text) {
                        applesOwnFolders.append(folder)
                    } else {
                        problems.append("\"applesOwnFolders\" has an entry that isn't a folder below ~/Library: \(text)")
                    }
                }
            } else {
                problems.append("\"applesOwnFolders\" isn't a list of folders")
            }
        }
        let healthchecks = optionalObject(top, "healthchecks").flatMap { self.healthchecks($0) }
        let grafana = optionalObject(top, "grafana").flatMap { self.grafana($0) }
        let pushover = optionalObject(top, "pushover").flatMap { self.pushover($0) }

        guard let restic, let repository else { return nil }
        return Settings(restic: restic, repository: repository, sets: sets, pauseChoicesDays: pauseChoices,
                        openAtLogin: openAtLogin, healthchecks: healthchecks, grafana: grafana, pushover: pushover,
                        applesOwnFolders: applesOwnFolders)
    }

    /// A folder below the home folder's Library, as a full path without a slash at its end. nil for anything else:
    /// Library itself, a path outside it, a pattern, or a path with a part that isn't a name. It needn't exist.
    private func applesOwnFolder(_ text: String) -> String? {
        var folder = locations.expand(text)
        if folder.hasSuffix("/") { folder.removeLast() }
        let library = locations.home.path + "/Library/"
        guard folder.hasPrefix(library) else { return nil }
        let below = folder.dropFirst(library.count)
        let parts = below.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !below.contains(where: { "*?[".contains($0) }) else { return nil }
        return folder
    }

    private mutating func repository(_ dict: [String: Any]) -> Settings.Repository? {
        let place = "\"repository\""
        unknownKeys(dict, known: ["addressFile", "passwordFile", "host", "lockWaitMinutes"], in: place)
        let addressFile = path(dict, "addressFile", in: place)
        let passwordFile = path(dict, "passwordFile", in: place)
        let host = string(dict, "host", in: place)
        let wait = int(dict, "lockWaitMinutes", in: place)
        if let wait, wait < 0 { problems.append("\"lockWaitMinutes\" is below 0") }
        guard let addressFile, let passwordFile, let host, let wait else { return nil }
        return Settings.Repository(addressFile: addressFile, passwordFile: passwordFile, host: host, lockWaitMinutes: wait)
    }

    private mutating func backupSet(_ dict: [String: Any], index: Int) -> Settings.BackupSet? {
        let name = string(dict, "name", in: "set \(index + 1)")
        let place = name.map { "the set \"\($0)\"" } ?? "set \(index + 1)"
        unknownKeys(dict, known: ["name", "title", "paths", "excludeFiles", "skipCloudOnlyFiles", "schedule"], in: place)
        if let name, !Settings.isValidSetName(name) {
            problems.append("the name of \(place) isn't small letters, digits and hyphens")
        }
        let title = string(dict, "title", in: place)
        let paths = paths(dict, "paths", in: place)
        if let paths, paths.isEmpty { problems.append("\(place) has no path") }
        let excludeFiles = self.paths(dict, "excludeFiles", in: place)
        let skip = bool(dict, "skipCloudOnlyFiles", in: place)
        var schedule: [Settings.ScheduleEntry] = []
        // The list can be empty: nothing starts such a set by itself.
        if let list = array(dict, "schedule", in: place) {
            for entry in list {
                guard let entryDict = entry as? [String: Any] else {
                    problems.append("a schedule entry of \(place) isn't an object")
                    continue
                }
                schedule.append(scheduleEntry(entryDict, in: place))
            }
        }
        guard let name, let title, let paths, let excludeFiles, let skip else { return nil }
        return Settings.BackupSet(name: name, title: title, paths: paths, excludeFiles: excludeFiles,
                                  skipCloudOnlyFiles: skip, schedule: schedule)
    }

    private mutating func scheduleEntry(_ dict: [String: Any], in place: String) -> Settings.ScheduleEntry {
        let ranges: [(String, ClosedRange<Int>)] = [("minute", 0...59), ("hour", 0...23), ("day", 1...31),
                                                     ("weekday", 0...7), ("month", 1...12)]
        unknownKeys(dict, known: ranges.map { $0.0 }, in: "a schedule entry of \(place)")
        var values: [String: Int] = [:]
        for (key, range) in ranges where dict[key] != nil {
            guard let value = asInt(dict[key]!) else {
                problems.append("\"\(key)\" in a schedule entry of \(place) isn't a whole number")
                continue
            }
            if !range.contains(value) {
                problems.append("\"\(key)\" in a schedule entry of \(place) is \(value), outside \(range.lowerBound) to \(range.upperBound)")
            }
            values[key] = value
        }
        return Settings.ScheduleEntry(minute: values["minute"], hour: values["hour"], day: values["day"],
                                      weekday: values["weekday"], month: values["month"])
    }

    private mutating func healthchecks(_ dict: [String: Any]) -> Settings.Healthchecks? {
        let place = "\"healthchecks\""
        unknownKeys(dict, known: ["url", "apiKeyFile", "checks"], in: place)
        let url = address(dict, "url", in: place)
        let keyFile = path(dict, "apiKeyFile", in: place)
        var checks: [String]?
        if let list = array(dict, "checks", in: place) {
            checks = list.compactMap { $0 as? String }.filter { !$0.isEmpty }
            if checks?.count != list.count || list.isEmpty { problems.append("\"checks\" in \(place) isn't a list of names") }
        }
        guard let url, let keyFile, let checks else { return nil }
        return Settings.Healthchecks(url: url, apiKeyFile: keyFile, checks: checks)
    }

    private mutating func grafana(_ dict: [String: Any]) -> Settings.Grafana? {
        let place = "\"grafana\""
        unknownKeys(dict, known: ["url", "tokenFile", "matchers", "silenceMarginMinutes"], in: place)
        let url = address(dict, "url", in: place)
        let tokenFile = path(dict, "tokenFile", in: place)
        let margin = int(dict, "silenceMarginMinutes", in: place)
        if let margin, margin < 0 { problems.append("\"silenceMarginMinutes\" is below 0") }
        var matchers: [Settings.Matcher] = []
        var matchersRead = false
        if let list = array(dict, "matchers", in: place) {
            matchersRead = true
            for entry in list {
                guard let matcher = entry as? [String: Any] else {
                    problems.append("a matcher in \(place) isn't an object")
                    continue
                }
                let where_ = "a matcher in \(place)"
                unknownKeys(matcher, known: ["name", "value", "isRegex", "isEqual"], in: where_)
                let name = string(matcher, "name", in: where_)
                let value = string(matcher, "value", in: where_)
                let isRegex = bool(matcher, "isRegex", in: where_)
                let isEqual = bool(matcher, "isEqual", in: where_)
                if let name, let value, let isRegex, let isEqual {
                    matchers.append(Settings.Matcher(name: name, value: value, isRegex: isRegex, isEqual: isEqual))
                }
            }
        }
        if matchersRead, matchers.isEmpty, !problems.contains(where: { $0.contains("matcher in \(place)") }) {
            problems.append("\"matchers\" in \(place) is empty: a silence has to say which alerts it silences")
        }
        guard let url, let tokenFile, let margin, matchersRead else { return nil }
        return Settings.Grafana(url: url, tokenFile: tokenFile, matchers: matchers, silenceMarginMinutes: margin)
    }

    private mutating func pushover(_ dict: [String: Any]) -> Settings.Pushover? {
        let place = "\"pushover\""
        unknownKeys(dict, known: ["tokenFile", "userKeyFile"], in: place)
        let tokenFile = path(dict, "tokenFile", in: place)
        let userKeyFile = path(dict, "userKeyFile", in: place)
        guard let tokenFile, let userKeyFile else { return nil }
        return Settings.Pushover(tokenFile: tokenFile, userKeyFile: userKeyFile)
    }

    // MARK: - one value at a time

    private mutating func unknownKeys(_ dict: [String: Any], known: [String], in place: String) {
        for key in dict.keys.sorted() where !known.contains(key) {
            problems.append("\(place) has a key this app doesn't know: \"\(key)\"")
        }
    }

    private mutating func missing(_ key: String, in place: String) {
        problems.append("\(place) has no \"\(key)\"")
    }

    private mutating func string(_ dict: [String: Any], _ key: String, in place: String) -> String? {
        guard let value = dict[key] else { missing(key, in: place); return nil }
        guard let text = value as? String, !text.isEmpty else {
            problems.append("\"\(key)\" in \(place) isn't text")
            return nil
        }
        return text
    }

    private mutating func int(_ dict: [String: Any], _ key: String, in place: String) -> Int? {
        guard let value = dict[key] else { missing(key, in: place); return nil }
        guard let number = asInt(value) else {
            problems.append("\"\(key)\" in \(place) isn't a whole number")
            return nil
        }
        return number
    }

    private mutating func bool(_ dict: [String: Any], _ key: String, in place: String) -> Bool? {
        guard let value = dict[key] else { missing(key, in: place); return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            problems.append("\"\(key)\" in \(place) isn't true or false")
            return nil
        }
        return number.boolValue
    }

    private mutating func array(_ dict: [String: Any], _ key: String, in place: String) -> [Any]? {
        guard let value = dict[key] else { missing(key, in: place); return nil }
        guard let list = value as? [Any] else {
            problems.append("\"\(key)\" in \(place) isn't a list")
            return nil
        }
        return list
    }

    private mutating func object(_ dict: [String: Any], _ key: String, in place: String) -> [String: Any]? {
        guard let value = dict[key] else { missing(key, in: place); return nil }
        guard let object = value as? [String: Any] else {
            problems.append("\"\(key)\" in \(place) isn't an object")
            return nil
        }
        return object
    }

    private mutating func optionalObject(_ dict: [String: Any], _ key: String) -> [String: Any]? {
        guard let value = dict[key] else { return nil }
        guard let object = value as? [String: Any] else {
            problems.append("\"\(key)\" isn't an object")
            return nil
        }
        return object
    }

    /// A path that has to exist. "~" is resolved.
    private mutating func path(_ dict: [String: Any], _ key: String, in place: String) -> String? {
        guard let text = string(dict, key, in: place) else { return nil }
        return existing(text, key: key, in: place)
    }

    private mutating func paths(_ dict: [String: Any], _ key: String, in place: String) -> [String]? {
        guard let list = array(dict, key, in: place) else { return nil }
        var result: [String] = []
        for entry in list {
            guard let text = entry as? String, !text.isEmpty else {
                problems.append("\"\(key)\" in \(place) isn't a list of paths")
                return nil
            }
            result.append(existing(text, key: key, in: place))
        }
        return result
    }

    private mutating func existing(_ text: String, key: String, in place: String) -> String {
        let expanded = locations.expand(text)
        if !FileManager.default.fileExists(atPath: expanded) {
            problems.append("\"\(key)\" in \(place) names a path that doesn't exist: \(text)")
        }
        return expanded
    }

    /// A service's address. Only https: a key would cross the network unencrypted otherwise.
    private mutating func address(_ dict: [String: Any], _ key: String, in place: String) -> URL? {
        guard let text = string(dict, key, in: place) else { return nil }
        guard let url = URL(string: text), url.scheme == "https", url.host != nil, url.query == nil, url.fragment == nil else {
            problems.append("\"\(key)\" in \(place) isn't an https address without a query or fragment")
            return nil
        }
        return url
    }

    private func asInt(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) < 1e15 else { return nil }
        return number.intValue
    }
}
