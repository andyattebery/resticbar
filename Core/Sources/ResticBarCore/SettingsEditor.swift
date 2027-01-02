import Foundation

/// A service that the settings can name or leave out.
public enum Service: String, Codable, CaseIterable, Identifiable {
    case healthchecks
    case grafana
    case pushover

    public var id: String { rawValue }

    /// The keys it needs, in the order the window asks for them.
    public var secrets: [Secret] {
        switch self {
        case .healthchecks: return [.healthchecksKey]
        case .grafana: return [.grafanaToken]
        case .pushover: return [.pushoverToken, .pushoverUser]
        }
    }
}

/// One change to the settings, as the settings window hands it to the background program.
public enum SettingsChange: Codable, Equatable {
    case openAtLogin(Bool)
    case pauseChoices([Int])
    case lockWait(minutes: Int)
    case title(set: String, title: String)
    case skipCloudOnlyFiles(set: String, skip: Bool)
    case schedule(set: String, entries: [Settings.ScheduleEntry])
    case folders(set: String, folders: [String])
    case add(title: String, folders: [String], entries: [Settings.ScheduleEntry])
    case remove(set: String)
    /// `list` is the file's full path. The lines are in restic's form. A set's own list is made when the first entry goes into it.
    case excluded(set: String, list: String, removing: [String], adding: [String])
    /// What is nil stays as it is. A service that is switched off keeps its new values and stays off. One that was never set up
    /// needs both, and is on then.
    case healthchecks(url: String? = nil, checks: [String]? = nil)
    case grafana(url: String? = nil, marginMinutes: Int? = nil)
    case service(Service, on: Bool)

    /// Whether launchd's jobs have to follow.
    var touchesJobs: Bool {
        switch self {
        case .schedule, .add, .remove: return true
        default: return false
        }
    }

    /// Whether it has to wait until no backup runs.
    var needsQuiet: Bool {
        if case .folders = self { return true }
        return touchesJobs
    }
}

/// What the settings window shows.
public struct SettingsValues: Equatable {
    /// One list of what is left out.
    public struct List: Equatable, Identifiable {
        /// The file's full path.
        public var file: String
        /// The sets that use it, by name, in the settings' order.
        public var sets: [String]
        public var entries: [String]
        public var id: String { file }
    }

    /// Something that can be changed, for why it couldn't be saved.
    public enum Item: Hashable {
        case openAtLogin, pauseChoices, lockWait, margin
        case title(String), schedule(String), skip(String), removed(String)
        case service(Service), key(Secret)
        /// The fields of a service, for why one couldn't be saved.
        case address(Service), checks
    }

    public var settings: Settings
    public var lists: [List]
    /// The values of services that are switched off, kept so that they can be switched on again.
    public var kept: Settings.Services
    /// The passwords and keys that were saved in the window since an installer handed over its own.
    public var keysChangedHere: Set<Secret>

    public func lists(of set: String) -> [List] { lists.filter { $0.sets.contains(set) } }
}

extension Settings {
    /// The three services by themselves.
    public struct Services: Equatable {
        public var healthchecks: Healthchecks?
        public var grafana: Grafana?
        public var pushover = false

        public init(healthchecks: Healthchecks? = nil, grafana: Grafana? = nil, pushover: Bool = false) {
            self.healthchecks = healthchecks
            self.grafana = grafana
            self.pushover = pushover
        }
    }
}

public enum SettingsState: Equatable {
    case wrong([String])
    case right(SettingsValues)

    /// Whether the window takes this in the place of what it has. While it is closed it doesn't exchange its panes for what is wrong, or
    /// the other way round: SwiftUI gives a toolbar that is made in a closed window no icons and no names, and leaves it so when
    /// the window opens.
    public func replaces(_ shown: SettingsState?, isOpen: Bool) -> Bool {
        switch (self, shown) {
        case (.right, .right), (.wrong, .wrong): return true
        default: return isOpen
        }
    }
}

/// Reads the settings for the window, and changes them one thing at a time. Only the background program saves with it.
public struct SettingsEditor {
    /// Keys of its own beside the settings. `SettingsReader` doesn't know them, so they are no part of the settings.
    enum Extra {
        /// The settings as an installer last handed them over.
        static let installerSettings = "installerSettings"
        /// The text of each list at that time, by its path.
        static let installerLists = "installerLists"
        /// The names of the secrets that were saved in the window since.
        static let keysChangedHere = "keysChangedHere"
        /// The values of services that were switched off in the window.
        static let switchedOff = "switchedOffServices"
        static let all = [installerSettings, installerLists, keysChangedHere, switchedOff]
    }

    let locations: Locations

    public init(locations: Locations) {
        self.locations = locations
    }

    // MARK: - reading

    public func state() -> SettingsState {
        switch SettingsReader.read(locations: locations) {
        case .wrong(let problems): return .wrong(problems)
        case .ok(let settings):
            let extra = locations.preferences.read(Extra.all)
            return .right(SettingsValues(settings: settings, lists: SettingsEditor.lists(of: settings), kept: kept(extra),
                                         keysChangedHere: Set((extra[Extra.keysChangedHere] as? [String] ?? []).compactMap(Secret.init(rawValue:)))))
        }
    }

    /// Every list that a set uses, once, in the settings' order.
    static func lists(of settings: Settings) -> [SettingsValues.List] {
        var files: [String] = []
        for file in settings.sets.flatMap({ $0.excludeFiles }) where !files.contains(file) { files.append(file) }
        return files.map { file in
            SettingsValues.List(file: file, sets: settings.sets.filter { $0.excludeFiles.contains(file) }.map { $0.name },
                                entries: LeftOut.entries(text(of: file)))
        }
    }

    static func text(of list: String) -> String {
        FileManager.default.contents(atPath: list).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func kept(_ extra: [String: Any]) -> Settings.Services {
        services(extra[Extra.switchedOff] as? [String: Any] ?? [:])
    }

    /// The services out of a dictionary that has nothing else of the settings.
    private func services(_ raw: [String: Any]) -> Settings.Services {
        var whole: [String: Any] = ["restic": "/", "repository": ["host": "-", "lockWaitMinutes": 0]]
        for service in Service.allCases { whole[service.rawValue] = raw[service.rawValue] }
        guard let read = SettingsReader.asFarAsReadable(whole, locations: locations) else { return Settings.Services() }
        return Settings.Services(healthchecks: read.healthchecks, grafana: read.grafana, pushover: read.pushover)
    }

    /// How long a backup waits for a locked repository: "6 hours".
    public static func wait(_ minutes: Int) -> String {
        if minutes == 0 { return "no wait" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }

    // MARK: - one change

    /// Settings as they would be, with what has to be written besides.
    struct Next {
        var settings: [String: Any]
        var switchedOff: [String: Any]
        /// A list's file with its new text.
        var list: (file: URL, text: String)?
    }

    struct Refused: Error {
        var problems: [String]
        init(_ problem: String) { problems = [problem] }
        init(_ problems: [String]) { self.problems = problems }
    }

    /// Why this change can't be saved, or nothing. For the window, while the owner types: it saves nothing.
    public func problems(with change: SettingsChange) -> [String] {
        switch next(change) {
        case .success: return []
        case .failure(let refused): return refused.problems
        }
    }

    /// The saved settings with this change in them, checked. What was saved before and has gone wrong since, as a folder
    /// that was deleted, is no reason to refuse another change.
    func next(_ change: SettingsChange) -> Result<Next, Refused> {
        let saved = locations.preferences.read(SettingsReader.keys)
        guard !saved.isEmpty, case .ok(let now) = SettingsReader.check(saved, locations: locations, folders: .none) else {
            return .failure(Refused("Settings error. Run the installer again."))
        }
        var next = Next(settings: saved, switchedOff: locations.preferences.read([Extra.switchedOff])[Extra.switchedOff] as? [String: Any] ?? [:])
        do {
            try apply(change, to: &next, now: now)
        } catch let refused as Refused {
            return .failure(refused)
        } catch {
            return .failure(Refused(error.localizedDescription))
        }
        // A new list is only written when the settings are right.
        var checked = next.settings
        if let file = next.list?.file.path, !FileManager.default.fileExists(atPath: file) { checked["sets"] = SettingsEditor.without(list: file, in: checked["sets"]) }
        let before = Set(now.sets.flatMap { $0.paths })
        switch SettingsReader.check(checked, locations: locations, folders: .new(besides: before)) {
        case .ok: return .success(next)
        case .wrong(let problems): return .failure(Refused(problems))
        }
    }

    private static func without(list: String, in sets: Any?) -> Any? {
        guard var sets = sets as? [[String: Any]] else { return sets }
        for index in sets.indices {
            sets[index]["excludeFiles"] = (sets[index]["excludeFiles"] as? [String])?.filter { $0 != list }
        }
        return sets
    }

    private func apply(_ change: SettingsChange, to next: inout Next, now: Settings) throws {
        func changeSet(_ name: String, _ body: (inout [String: Any]) -> Void) throws {
            guard var sets = next.settings["sets"] as? [[String: Any]], let index = sets.firstIndex(where: { $0["name"] as? String == name }) else {
                throw Refused("This backup no longer exists.")
            }
            body(&sets[index])
            next.settings["sets"] = sets
        }
        /// A service's values, and whether they are only kept because it is switched off.
        func saved(_ service: Service) -> (values: [String: Any], isOff: Bool) {
            if let values = next.settings[service.rawValue] as? [String: Any] { return (values, false) }
            let kept = next.switchedOff[service.rawValue] as? [String: Any]
            return (kept ?? [:], kept != nil)
        }
        func keep(_ values: [String: Any], as service: Service, isOff: Bool) {
            if isOff { next.switchedOff[service.rawValue] = values } else { next.settings[service.rawValue] = values }
        }
        switch change {
        case .openAtLogin(let on):
            next.settings["openAtLogin"] = on
        case .pauseChoices(let days):
            next.settings["pauseChoicesDays"] = Array(Set(days)).sorted()
        case .lockWait(let minutes):
            var repository = next.settings["repository"] as? [String: Any] ?? [:]
            repository["lockWaitMinutes"] = minutes
            next.settings["repository"] = repository
        case .title(let set, let title):
            let title = try checked(title: title)
            try changeSet(set) { $0["title"] = title }
        case .skipCloudOnlyFiles(let set, let skip):
            try changeSet(set) { $0["skipCloudOnlyFiles"] = skip }
        case .schedule(let set, let entries):
            // A set without a schedule can be loaded anew as it is.
            guard !entries.isEmpty || now.set(named: set)?.schedule.isEmpty == true else { throw Refused("Choose a schedule.") }
            try changeSet(set) { $0["schedule"] = entries.map(SettingsEditor.raw) }
        case .folders(let name, let folders):
            guard var set = now.set(named: name) else { throw Refused("This backup no longer exists.") }
            set.paths = try checked(folders: folders, for: name, now: now)
            try checkThatSomethingIsLeft(of: set.paths, title: set.title, lists: SettingsEditor.lists(of: now).filter { $0.sets.contains(name) })
            try changeSet(name) { $0["paths"] = set.paths.map(locations.shorten) }
        case .add(let title, let folders, let entries):
            let title = try checked(title: title)
            let folders = try checked(folders: folders, for: nil, now: now)
            guard !entries.isEmpty else { throw Refused("Choose a schedule.") }
            let name = freeName(for: title, now: now)
            let list = locations.listFile(forSet: name)
            // What every backup has excluded this one has too.
            let shared = SettingsEditor.lists(of: now).filter { $0.sets.count == now.sets.count }
            try checkThatSomethingIsLeft(of: folders, title: title, lists: shared)
            next.settings["sets"] = (next.settings["sets"] as? [[String: Any]] ?? []) + [[
                "name": name, "title": title, "paths": folders.map(locations.shorten), "excludeFiles": shared.map { $0.file } + [list.path],
                "skipCloudOnlyFiles": true, "schedule": entries.map(SettingsEditor.raw)]]
            next.list = (list, "")
        case .remove(let name):
            guard now.sets.count > 1 else { throw Refused("At least one backup is required.") }
            guard now.set(named: name) != nil else { throw Refused("This backup no longer exists.") }
            next.settings["sets"] = (next.settings["sets"] as? [[String: Any]] ?? []).filter { $0["name"] as? String != name }
        case .excluded(let name, let file, let removing, let adding):
            guard let set = now.set(named: name) else { throw Refused("This backup no longer exists.") }
            let list = SettingsEditor.lists(of: now).first { $0.file == file && $0.sets.contains(name) }
            let own = locations.listFile(forSet: name).path
            guard list != nil || file == own else { throw Refused("This list no longer exists.") }
            let problems = adding.compactMap { LeftOut.problem($0, sets: list.map { list in now.sets.filter { list.sets.contains($0.name) } } ?? [set]) }
            guard problems.isEmpty else { throw Refused(problems) }
            guard list != nil else {
                // A file of that name can be left from before. No set uses it, and what is in it is written over.
                next.list = (URL(fileURLWithPath: own), LeftOut.changed("", removing: [], adding: adding))
                try changeSet(name) { $0["excludeFiles"] = ($0["excludeFiles"] as? [String] ?? []) + [own] }
                return
            }
            // Never written over: what is in it would come into the next backup.
            guard let text = FileManager.default.contents(atPath: file).flatMap({ String(data: $0, encoding: .utf8) }) else {
                throw Refused("The list “\(locations.shorten(file))” can’t be read.")
            }
            next.list = (URL(fileURLWithPath: file), LeftOut.changed(text, removing: removing, adding: adding))
        case .healthchecks(let url, let checks):
            var (values, isOff) = saved(.healthchecks)
            if let url { values["url"] = try checked(address: url) }
            if let checks {
                var names: [String] = []
                for name in checks.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty && !names.contains(name) { names.append(name) }
                guard !names.isEmpty else { throw Refused("Name at least one check, as Healthchecks shows it.") }
                values["checks"] = names
            }
            keep(values, as: .healthchecks, isOff: isOff)
        case .grafana(let url, let margin):
            try checkNoSilenceIsOpen()
            var (values, isOff) = saved(.grafana)
            guard !values.isEmpty else { throw Refused("An installer has to name the alerts that a pause silences first.") }
            if let url { values["url"] = try checked(address: url) }
            if let margin {
                guard margin >= 0 else { throw Refused("The time after a pause can't be below 0.") }
                values["silenceMarginMinutes"] = margin
            }
            keep(values, as: .grafana, isOff: isOff)
        case .service(let service, let on):
            let key = service.rawValue
            if service == .grafana { try checkNoSilenceIsOpen() }
            if on {
                guard let value = next.settings[key].flatMap({ ($0 as? Bool) == false ? nil : $0 }) ?? next.switchedOff[key] ?? (service == .pushover ? true : nil) else {
                    throw Refused("It isn’t set up yet.")
                }
                next.settings[key] = value
                next.switchedOff[key] = nil
            } else if let value = next.settings[key], (value as? Bool) != false {
                next.switchedOff[key] = value
                next.settings[key] = nil
            }
        }
    }

    static func raw(_ entry: Settings.ScheduleEntry) -> [String: Any] {
        var raw: [String: Any] = [:]
        for (key, value) in [("minute", entry.minute), ("hour", entry.hour), ("day", entry.day), ("weekday", entry.weekday), ("month", entry.month)] {
            if let value { raw[key] = value }
        }
        return raw
    }

    /// While there is a pause file Grafana has a silence, or may have one, that only its settings of now can end.
    private func checkNoSilenceIsOpen() throws {
        if FileManager.default.fileExists(atPath: StateStore(folder: locations.stateFolder).pauseFile.path) {
            throw Refused("A pause's silence is still being looked after. Grafana can be changed when it is over.")
        }
    }

    // MARK: - what was typed or chosen

    private func checked(title: String) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Refused("Enter a name.") }
        return title
    }

    private func checkThatSomethingIsLeft(of folders: [String], title: String, lists: [SettingsValues.List]) throws {
        for line in lists.flatMap({ $0.entries }) where folders.contains(where: { LeftOut.leavesOutAll(of: $0, line) }) {
            throw Refused("“\(LeftOut.shown(line, home: locations.home.path))” excludes everything in \(title).")
        }
    }

    /// Full paths, each once, with links resolved: restic stores a link as a link, and nothing of what it leads to.
    private func checked(folders: [String], for name: String?, now: Settings) throws -> [String] {
        var paths: [String] = []
        // One that is saved already is left as it is, also when it is gone by now.
        let saved = Set(name.flatMap { now.set(named: $0) }?.paths ?? [])
        for folder in folders.map(locations.expand) {
            let path = saved.contains(folder) ? folder : resolved(folder)
            if !saved.contains(folder) {
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
                    throw Refused("The folder “\(locations.shorten(path))” can’t be found.")
                }
            }
            if !paths.contains(path) { paths.append(path) }
        }
        guard !paths.isEmpty else { throw Refused("Add a folder.") }
        if let other = now.sets.first(where: { $0.name != name && Snapshots.normalised($0.paths) == Snapshots.normalised(paths) }) {
            throw Refused("\(other.title) already backs up these folders.")
        }
        return paths
    }

    /// Where a path really leads. The home folder can itself be behind a link, and what is in it keeps its "~".
    private func resolved(_ path: String) -> String {
        func real(_ path: String) -> String? {
            realpath(path, nil).map { found in
                defer { free(found) }
                return String(cString: found)
            }
        }
        guard let found = real(path) else { return path }
        guard let home = real(locations.home.path) else { return found }
        return found == home || found.hasPrefix(home + "/") ? locations.home.path + found.dropFirst(home.count) : found
    }

    private func checked(address: String) throws -> String {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme == "https", url.host != nil, url.query == nil, url.fragment == nil else {
            throw Refused("Enter an address that starts with https:// and has no ? or #.")
        }
        return address
    }

    /// A name for a new set, made from its title: part of a launchd label and of file names. None that was ever used, or the
    /// new set would take over what an old one left behind.
    func freeName(for title: String, now: Settings) -> String {
        let plain = (title.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? title).lowercased()
        let words = plain.split { !Settings.isValidSetName(String($0)) || $0 == "-" }
        let base = words.isEmpty ? "backup" : words.joined(separator: "-")
        let store = StateStore(folder: locations.stateFolder)
        let failed = store.read(AlertsState.self, from: store.alertsFile)?.sets ?? [:]
        func isTaken(_ name: String) -> Bool {
            now.set(named: name) != nil || failed[name] != nil
                || [store.lastFile(set: name), store.runFile(set: name), store.setLockFile(set: name), locations.jobFile(forSet: name),
                    locations.listFile(forSet: name), locations.launchdLog(forSet: name)].contains { FileManager.default.fileExists(atPath: $0.path) }
        }
        return isTaken(base) ? (2...).lazy.map { "\(base)-\($0)" }.first { !isTaken($0) }! : base
    }

    /// The titles of other sets that leave this one's folder out: without this set nothing backs it up.
    public static func setsThatLeaveOut(_ name: String, in values: SettingsValues) -> [String] {
        guard let set = values.settings.set(named: name) else { return [] }
        return values.settings.sets.filter { other in
            other.name != name && set.paths.allSatisfy { path in
                other.paths.contains { path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/") }
                    && values.lists(of: other.name).contains { $0.entries.contains { LeftOut.leavesOutAll(of: path, $0) } }
            }
        }.map { $0.title }
    }

    // MARK: - saving

    /// Saves what differs, in one call. nil when macOS didn't take it.
    func save(_ next: Next) -> [String]? {
        let saved = locations.preferences.read(SettingsReader.keys + Extra.all)
        var values: [String: Any] = [:], gone: [String] = []
        for key in SettingsReader.keys {
            switch (saved[key], next.settings[key]) {
            case (let old?, let new?): if SettingsEditor.differ(old, new) { values[key] = new }
            case (nil, let new?): values[key] = new
            case (_?, nil): gone.append(key)
            case (nil, nil): break
            }
        }
        let changed = (Array(values.keys) + gone).sorted()
        if next.switchedOff.isEmpty {
            if saved[Extra.switchedOff] != nil { gone.append(Extra.switchedOff) }
        } else if saved[Extra.switchedOff].map({ SettingsEditor.differ($0, next.switchedOff) }) ?? true {
            values[Extra.switchedOff] = next.switchedOff
        }
        guard !values.isEmpty || !gone.isEmpty else { return [] }
        return locations.preferences.write(values, removing: gone) ? changed : nil
    }

    /// As text of a property list. As values 1 and true are equal, and only one of them is right.
    static func differ(_ a: Any, _ b: Any) -> Bool { text(a) != text(b) }

    private static func text(_ value: Any) -> Data {
        // Right settings hold only what a property list can hold.
        (try? PropertyListSerialization.data(fromPropertyList: ["value": value], format: .xml, options: 0)) ?? Data()
    }
}
