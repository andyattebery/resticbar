import Foundation

/// The messages for the owner's phone that are still to be sent: `unsent` in alerts.json.
public enum PhoneMessages {
    /// A message that has waited this long is dropped: it is no news any more.
    public static let maxAge: TimeInterval = 7 * 86400
    /// After Pushover refused a message, the same request "will not work" again. So nothing is sent until
    /// one of its keys was saved anew, or this long has passed.
    public static let waitAfterRefusal: TimeInterval = 86400

    /// Whether a refusal still keeps every message back. One that is dated ahead of the clock, as after the clock was set back,
    /// doesn't. One second ahead is its own rounding.
    static func holdsBack(_ refused: Date, now: Date) -> Bool {
        refused.timeIntervalSince(now) <= 1 && now.timeIntervalSince(refused) < waitAfterRefusal
    }

    /// Sends what is still to be sent, the newest message of each set, and returns how many were sent.
    /// `client` is nil when the settings have no Pushover: nothing can be sent then, and nothing is kept.
    /// `say` gets a line for the log. No line holds a key.
    @discardableResult
    public static func sendPending(client: PushoverClient?, store: StateStore, now: Date,
                                   lockPatience: TimeInterval = AlertPolicy.lockPatience, say: (String) -> Void) -> Int {
        /// Changes alerts.json under the lock on the state folder, and hands back what `body` does.
        func change<T>(_ body: (inout AlertsState) -> T) -> T {
            let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
            defer { lock?.unlock() }
            var alerts = store.read(AlertsState.self, from: store.alertsFile) ?? AlertsState()
            let before = alerts
            let result = body(&alerts)
            if alerts != before {
                do {
                    try store.write(alerts, to: store.alertsFile)
                } catch {
                    say("phone: the list of unsent messages couldn't be written: \(error.localizedDescription)")
                }
            }
            return result
        }

        guard let client else {
            let dropped = change { alerts -> Int in
                defer { (alerts.unsent, alerts.notSentSince) = ([], nil) }
                return alerts.unsent.count
            }
            if dropped > 0 { say("phone: no Pushover in the settings, \(dropped) unsent dropped") }
            return 0
        }
        // Another helper is sending. It reads the list again before it lets go, so nothing is left behind.
        guard let phoneLock = FileLock.tryLock(at: store.phoneLockFile) else { return 0 }
        defer { phoneLock.unlock() }

        // Refused, and nothing has changed since: not again yet.
        if let refused = change({ $0.refused }), holdsBack(refused, now: now), !client.keysChanged(since: refused) { return 0 }

        var tried: Set<String> = []
        var sent = 0
        while true {
            // Afresh at every turn: another helper may have added a message, or one that replaces an older one.
            let next = change { alerts -> OwnerMessage? in
                let (kept, dropped) = prune(alerts.unsent, now: now)
                dropped.forEach { say("phone: dropped \"\($0.message.title)\", \($0.why)") }
                alerts.unsent = kept
                if kept.isEmpty { alerts.notSentSince = nil }
                return kept.first { !tried.contains(key($0)) }
            }
            guard let message = next else { return sent }
            tried.insert(key(message))
            switch client.send(title: message.title, text: message.text, time: message.time) {
            case .sent:
                change { alerts in
                    alerts.unsent.removeAll { key($0) == key(message) }
                    alerts.refused = nil
                    alerts.notSentSince = nil
                }
                say("phone: sent \"\(message.title)\"")
                sent += 1
            case .refused(let words):
                // To the next whole second: the file keeps whole seconds, and a key that was saved in
                // the same second, before the refusal, must not look newer than it.
                change { alerts in
                    alerts.refused = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.up))
                    alerts.notSentSince = alerts.notSentSince ?? now
                }
                say("phone: not sent, \(words). Not tried again until one of Pushover's keys is saved anew, or for a day")
                return sent
            case .notNow(let words):
                change { alerts in alerts.notSentSince = alerts.notSentSince ?? now }
                say("phone: not sent, \(words)")
                return sent
            }
        }
    }

    private static func key(_ message: OwnerMessage) -> String {
        "\(message.number)@\(message.time.timeIntervalSince1970)"
    }

    /// What stays, oldest first: nothing older than `maxAge`, and of each set only the newest.
    static func prune(_ unsent: [OwnerMessage], now: Date) -> (kept: [OwnerMessage], dropped: [(message: OwnerMessage, why: String)]) {
        var kept: [OwnerMessage] = []
        var dropped: [(message: OwnerMessage, why: String)] = []
        let ordered = unsent.sorted { ($0.time, $0.number) < ($1.time, $1.number) }
        for (index, message) in ordered.enumerated() {
            if now.timeIntervalSince(message.time) > maxAge {
                dropped.append((message, "older than 7 days"))
            } else if ordered[(index + 1)...].contains(where: { $0.set == message.set }) {
                dropped.append((message, "a newer message of its set waits"))
            } else {
                kept.append(message)
            }
        }
        return (kept, dropped)
    }
}
