import Foundation

/// alerts.json: for each set with a failure on, since when, the worst that was reported, and the failed run's record.
/// And the messages for the phone that are still to be sent.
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
    /// The messages for the phone that are still to be sent, oldest first.
    public var unsent: [OwnerMessage]
    /// When Pushover last refused a message. Nothing is sent until one of its keys is newer than this, or a day has passed.
    public var refused: Date?
    /// Since when messages for the phone wait and none has got through, whichever they are: a newer one of a set takes the older
    /// one's place. nil when none waits.
    public var notSentSince: Date?

    public init(sets: [String: Failure] = [:], unsent: [OwnerMessage] = [], refused: Date? = nil, notSentSince: Date? = nil) {
        self.sets = sets
        self.unsent = unsent
        self.refused = refused
        self.notSentSince = notSentSince
    }

    /// A file from before the phone's messages has no `unsent`: that reads as none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sets = try container.decode([String: Failure].self, forKey: .sets)
        unsent = try container.decodeIfPresent([OwnerMessage].self, forKey: .unsent) ?? []
        refused = try container.decodeIfPresent(Date.self, forKey: .refused)
        notSentSince = try container.decodeIfPresent(Date.self, forKey: .notSentSince)
    }
}

/// Decides whether a run's result is news. A failure that lasts is reported once, and once more
/// if it goes from "some files couldn't be read" to a run that stored nothing. A good run after
/// a failure is reported once.
public enum AlertPolicy {
    /// How long a run waits for the lock on the files it shares with the other sets' runs.
    public static let lockPatience: TimeInterval = 30

    /// Records a finished run and returns the message it made, if it was news.
    /// `title` is the set's title for the owner. With `forThePhone` the message also waits to be sent to the phone.
    /// `complain` gets a line for the log when a file couldn't be written.
    @discardableResult
    public static func record(result: LastResult, title: String, store: StateStore, now: Date, zone: TimeZone = .current,
                              locale: Locale = .current, forThePhone: Bool = false, lockPatience: TimeInterval = AlertPolicy.lockPatience,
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
                // After wrong settings, a failure of another kind is news: the owner was told to fix a
                // file, has fixed it, and the phone never had the first one.
                if entry.result.outcome == .badSettings, result.outcome != .badSettings {
                    entry.reported = level
                    news = failure
                }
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
            news = (.goodAgain, ProblemText.goodAgainTitle(title), ProblemText.goodAgainText(since: on.since, zone: zone, locale: locale))
        } else {
            // A good run with no failure on, a cancelled run, and one that a restart cut off change nothing.
            return nil
        }

        do {
            var message: OwnerMessage?
            if let news {
                message = try OwnerMessages(store: store).append(time: now, set: result.set, kind: news.kind, title: news.title, text: news.text)
                if forThePhone, var message {
                    // The phone's copy has none of restic's own words.
                    if news.kind == .failure { message.text = ProblemText.phoneMessage(for: result) }
                    alerts.unsent.append(message)
                }
            }
            try store.write(alerts, to: store.alertsFile)
            return message
        } catch {
            complain("what the owner is told couldn't be written: \(error.localizedDescription)")
            return nil
        }
    }
}
