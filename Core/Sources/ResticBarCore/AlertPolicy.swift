import Foundation

/// alerts.json: for each set with a failure on, since when, the worst that was reported, and the failed run's record.
public struct AlertsState: Codable, Equatable {
    public enum Reported: String, Codable {
        /// A backup was stored, without the files that couldn't be read.
        case unreadable
        case nothingStored = "nothing-stored"
    }

    public struct Failure: Codable, Equatable {
        public var since: Date
        public var reported: Reported
        public var result: LastResult

        public init(since: Date, reported: Reported, result: LastResult) {
            self.since = since
            self.reported = reported
            self.result = result
        }
    }

    public var sets: [String: Failure]

    public init(sets: [String: Failure] = [:]) {
        self.sets = sets
    }
}

/// Decides whether a run's result is news. A failure that lasts is reported once, and once more
/// if it goes from "some files couldn't be read" to a run that stored nothing. A good run after
/// a failure is reported once.
public enum AlertPolicy {
    /// How long a run waits for the lock on the files it shares with the other sets' runs.
    public static let lockPatience: TimeInterval = 30

    /// Records a finished run and returns the message it made, if it was news.
    /// `title` is the set's title for the owner. `complain` gets a line for the log when a file couldn't be written.
    @discardableResult
    public static func record(result: LastResult, title: String, store: StateStore, now: Date, zone: TimeZone = .current,
                              lockPatience: TimeInterval = AlertPolicy.lockPatience,
                              complain: (String) -> Void = { _ in }) -> OwnerMessage? {
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        if lock == nil { complain("the lock on the state folder couldn't be had; going on without it") }
        defer { lock?.unlock() }
        var alerts = store.read(AlertsState.self, from: store.alertsFile) ?? AlertsState()
        let on = alerts.sets[result.set]
        var news: (kind: OwnerMessage.Kind, title: String, text: String)?

        if result.outcome.isFailure {
            let level: AlertsState.Reported = result.outcome == .unreadable ? .unreadable : .nothingStored
            let failure = (OwnerMessage.Kind.failure, ProblemText.failureTitle(title), ProblemText.message(for: result))
            if var entry = on {
                entry.result = result
                if level == .nothingStored, entry.reported == .unreadable {
                    entry.reported = .nothingStored
                    news = failure
                }
                alerts.sets[result.set] = entry
            } else {
                alerts.sets[result.set] = AlertsState.Failure(since: now, reported: level, result: result)
                news = failure
            }
        } else if result.outcome == .ok, let on {
            alerts.sets[result.set] = nil
            news = (.goodAgain, ProblemText.goodAgainTitle(title), ProblemText.goodAgainText(since: on.since, zone: zone))
        } else {
            // A good run with no failure on, a cancelled run, and one that a restart cut off change nothing.
            return nil
        }

        do {
            try store.write(alerts, to: store.alertsFile)
            guard let news else { return nil }
            return try OwnerMessages(store: store).append(time: now, set: result.set, kind: news.kind, title: news.title, text: news.text)
        } catch {
            complain("what the owner is told couldn't be written: \(error.localizedDescription)")
            return nil
        }
    }
}
