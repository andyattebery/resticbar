import Foundation

/// What the helper is doing for one set right now: run-<set>.json.
public struct RunState: Codable, Equatable {
    public enum Phase: String, Codable {
        case waiting
        case running
    }

    public var set: String
    public var started: Date
    public var phase: Phase
    /// When this phase began.
    public var since: Date
    /// Absent until restic's first status line.
    public var progress: ResticStatus?
}

/// A set's last finished run: last-<set>.json.
public struct LastResult: Codable, Equatable {
    public struct UnreadableItem: Codable, Equatable {
        public var item: String
        public var message: String
        /// The item's data protection class, when macOS gave one.
        public var protectionClass: Int?
    }

    public struct Unreadable: Codable, Equatable {
        /// How many items restic couldn't read in all.
        public var count: Int
        /// The first of them, at most `LastResult.maxUnreadableItems`.
        public var items: [UnreadableItem]
    }

    public static let maxUnreadableItems = 500

    public var set: String
    public var started: Date
    public var ended: Date
    public var outcome: Outcome
    /// Absent when restic didn't run, or when a signal ended it.
    public var resticExitCode: Int32?
    public var message: String
    public var unreadable: Unreadable
    /// The items of Apple's own that macOS kept closed. They aren't in `unreadable`, and don't make a run a failure.
    public var applesOwn: Unreadable = Unreadable(count: 0, items: [])
    /// Absent when restic stored nothing.
    public var stored: ResticSummary?
    /// When the set last had a run that ended `ok`.
    public var lastOk: Date?
    /// Which of the repository's two secrets the keychain didn't give, and why: after `keychain-refused` alone. nil then too for a record
    /// of a version before 0.7.1, and for a reason that this version doesn't know.
    public var keychain: SecretsMissing?
}

extension LastResult {
    /// A file from before `applesOwn` has none of it: that reads as none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        set = try container.decode(String.self, forKey: .set)
        started = try container.decode(Date.self, forKey: .started)
        ended = try container.decode(Date.self, forKey: .ended)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        resticExitCode = try container.decodeIfPresent(Int32.self, forKey: .resticExitCode)
        message = try container.decode(String.self, forKey: .message)
        unreadable = try container.decode(Unreadable.self, forKey: .unreadable)
        applesOwn = try container.decodeIfPresent(Unreadable.self, forKey: .applesOwn) ?? Unreadable(count: 0, items: [])
        stored = try container.decodeIfPresent(ResticSummary.self, forKey: .stored)
        lastOk = try container.decodeIfPresent(Date.self, forKey: .lastOk)
        keychain = try? container.decodeIfPresent(SecretsMissing.self, forKey: .keychain)
    }
}

/// The newest backup of each set as the repository lists it: repository.json.
public struct RepositoryState: Codable, Equatable {
    public struct SetState: Codable, Equatable {
        public var time: Date
        public var snapshotId: String
    }

    /// When the repository last answered.
    public var asked: Date?
    /// When an asking failed. The next good asking removes it.
    public var askFailed: Date?
    public var sets: [String: SetState]

    public init(asked: Date? = nil, askFailed: Date? = nil, sets: [String: SetState] = [:]) {
        self.asked = asked
        self.askFailed = askFailed
        self.sets = sets
    }
}

/// The state folder. A file is never changed in place: the new content is written beside it
/// and renamed over it, so a reader sees the old file or the new one, never half of one.
public struct StateStore {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func runFile(set: String) -> URL { folder.appendingPathComponent("run-\(set).json") }
    public func lastFile(set: String) -> URL { folder.appendingPathComponent("last-\(set).json") }
    /// How the set's last ping went.
    public func pingFile(set: String) -> URL { folder.appendingPathComponent("ping-\(set).json") }
    public var repositoryFile: URL { folder.appendingPathComponent("repository.json") }
    public var jobsFile: URL { folder.appendingPathComponent("jobs.json") }
    public var alertsFile: URL { folder.appendingPathComponent("alerts.json") }
    public var notificationsFile: URL { folder.appendingPathComponent("notifications.json") }
    public var postedFile: URL { folder.appendingPathComponent("posted.json") }
    public var pauseFile: URL { folder.appendingPathComponent("pause.json") }
    /// How the last call of the pause script went, when it failed.
    public var pauseScriptFile: URL { folder.appendingPathComponent("pause-script.json") }
    /// Held by the one helper that is running the pause script.
    public var pauseScriptLockFile: URL { folder.appendingPathComponent("pause-script.lock") }
    /// Held by the one helper that is sending to the phone.
    public var phoneLockFile: URL { folder.appendingPathComponent("phone.lock") }
    public func setLockFile(set: String) -> URL { folder.appendingPathComponent("run-\(set).lock") }
    public var runLockFile: URL { folder.appendingPathComponent("run.lock") }
    /// Held by the one helper that restores.
    public var restoreLockFile: URL { folder.appendingPathComponent("restore.lock") }
    /// The record of a restore into a new folder that runs, or that didn't finish.
    public var restoreFile: URL { folder.appendingPathComponent("restore.json") }
    /// Held by whatever saves settings or writes and loads the jobs.
    public var settingsLockFile: URL { folder.appendingPathComponent("settings.lock") }
    public var sharedLockFile: URL { folder.appendingPathComponent(".lock") }

    public func read<T: Decodable>(_ type: T.Type, from file: URL) -> T? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    public func write<T: Encodable>(_ value: T, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(value)
        data.append(0x0A)
        try data.write(to: file, options: .atomic)
    }

    public func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }
}
