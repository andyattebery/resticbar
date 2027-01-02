import Foundation

/// pause.json: a pause of the backups. It is there while the pause is on, and until somebody has noticed that it is over.
public struct PauseState: Codable, Equatable {
    public var started: Date
    public var ends: Date

    public init(started: Date, ends: Date) {
        self.started = started
        self.ends = ends
    }

    /// No backup starts while this holds.
    public func isOn(_ now: Date) -> Bool { ends > now }
}

/// The pause, used by both programs. pause.json is changed only under the lock on the state folder.
public enum Pause {
    public static let maxDays = 365

    /// The file as it can be after a version before 0.7.0, which left it there after a pause's end.
    private struct Old: Decodable {
        var ended: Date?
    }

    /// A whole number of days from 1 to `maxDays`, as the window "Pause Backups" has it in its field. Else nil.
    public static func days(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ ("0"..."9").contains($0) }), let days = Int(trimmed),
              (1...maxDays).contains(days) else { return nil }
        return days
    }

    /// The pause that is on, or that is over and that nobody has noticed yet.
    public static func read(store: StateStore) -> PauseState? {
        isOld(store) ? nil : store.read(PauseState.self, from: store.pauseFile)
    }

    /// Whether the file is of a pause that has ended, and whose sets were started then.
    private static func isOld(_ store: StateStore) -> Bool { store.read(Old.self, from: store.pauseFile)?.ended != nil }

    /// Starts a pause of that many days, each 24 hours, and gives it back. nil: one is on, or it couldn't be written.
    public static func start(days: Int, store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> PauseState? {
        // The folder first: without it the lock could never be had, and the click would wait for nothing.
        guard (try? store.makeFolder()) != nil else { return nil }
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        defer { lock?.unlock() }
        if let before = read(store: store), before.isOn(now) { return nil }
        let state = PauseState(started: now, ends: now.addingTimeInterval(TimeInterval(days) * 86400))
        return (try? store.write(state, to: store.pauseFile)) == nil ? nil : state
    }

    /// Ends a pause that is on. True for the one caller that ended it, who then starts the sets.
    public static func end(store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> Bool {
        delete(store: store, lockPatience: lockPatience) { $0.isOn(now) }
    }

    /// Ends a pause that has run out. True for the one caller that noticed, who then starts the sets.
    public static func finishIfOver(store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> Bool {
        if isOld(store) { delete(old: store, lockPatience: lockPatience) }
        return delete(store: store, lockPatience: lockPatience) { !$0.isOn(now) }
    }

    /// Deletes the file if the pause in it is one of those. True only for whoever deleted it: if nobody can, nobody has ended the
    /// pause, or the sets would be started at every look.
    private static func delete(store: StateStore, lockPatience: TimeInterval, if isMeant: (PauseState) -> Bool) -> Bool {
        // Looked at first without the lock: both programs ask this often, and mostly there is nothing to do.
        guard let state = read(store: store), isMeant(state) else { return false }
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        defer { lock?.unlock() }
        // Another one can have ended it meanwhile, and a new pause can have begun.
        guard let state = read(store: store), isMeant(state) else { return false }
        return unlink(store.pauseFile.path) == 0
    }

    private static func delete(old store: StateStore, lockPatience: TimeInterval) {
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        defer { lock?.unlock() }
        if isOld(store) { store.remove(store.pauseFile) }
    }
}
