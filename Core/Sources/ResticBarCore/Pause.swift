import Foundation

/// pause.json: a pause of the backups, and the silences in Grafana that belong to it.
public struct PauseState: Codable, Equatable {
    public struct Trouble: Codable, Equatable {
        /// When the first request of this trouble failed.
        public var since: Date
        /// When the last one did.
        public var last: Date
        public var text: String

        public init(since: Date, last: Date, text: String) {
            self.since = since
            self.last = last
            self.text = text
        }
    }

    /// A silence that was asked for and may have been made: the request got no answer. It is written
    /// before the request goes out, so that a silence can never stand without a record of it.
    public struct Unsure: Codable, Equatable {
        /// The comment the silence was to have, by which Grafana is asked for it.
        public var comment: String
        /// When it was to end. After that it can't stand any more, and the note is dropped.
        public var endsAt: Date
        /// When the note was written. A request can still be completed a while after its answer was given up on.
        public var noted: Date?

        public init(comment: String, endsAt: Date, noted: Date? = nil) {
            self.comment = comment
            self.endsAt = endsAt
            self.noted = noted
        }
    }

    public var started: Date
    public var ends: Date
    /// When the pause was ended: by hand before `ends`, or `ends` itself once somebody noticed that it was over.
    public var ended: Date?
    /// The silence that should stand.
    public var silence: GrafanaClient.Silence?
    /// Silences that are still to be ended.
    public var old: [GrafanaClient.Silence]
    /// Silences that may have been made, still to be settled by asking Grafana.
    public var unsure: [Unsure]
    /// The last request to Grafana that failed, until a round without a failure.
    public var trouble: Trouble?

    public init(started: Date, ends: Date, ended: Date? = nil, silence: GrafanaClient.Silence? = nil,
                old: [GrafanaClient.Silence] = [], unsure: [Unsure] = [], trouble: Trouble? = nil) {
        self.started = started
        self.ends = ends
        self.ended = ended
        self.silence = silence
        self.old = old
        self.unsure = unsure
        self.trouble = trouble
    }

    /// `old` and `unsure` can be left out of the file: that reads as none.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        started = try container.decode(Date.self, forKey: .started)
        ends = try container.decode(Date.self, forKey: .ends)
        ended = try container.decodeIfPresent(Date.self, forKey: .ended)
        silence = try container.decodeIfPresent(GrafanaClient.Silence.self, forKey: .silence)
        old = try container.decodeIfPresent([GrafanaClient.Silence].self, forKey: .old) ?? []
        unsure = try container.decodeIfPresent([Unsure].self, forKey: .unsure) ?? []
        // A trouble of another shape must not make the pause itself unreadable.
        trouble = try? container.decodeIfPresent(Trouble.self, forKey: .trouble)
    }

    /// No backup starts while this holds.
    public func isOn(_ now: Date) -> Bool {
        ended == nil && ends > now
    }

    /// The pause has run out and nobody has started the sets yet.
    public func isOverAndUnnoticed(_ now: Date) -> Bool {
        ended == nil && ends <= now
    }

    /// When the silence that stands should end: a margin after the pause's end, whether the pause ran
    /// out or was ended by hand. So the first backups have arrived before the alert looks again.
    func wantedEnd(margin: TimeInterval) -> Date {
        (ended ?? ends).addingTimeInterval(margin)
    }

    /// Whether the silence on record is the one that should stand: it ends when that one should, neither later
    /// nor earlier. Earlier it is after the settings' margin was raised. Grafana keeps whole seconds.
    func silenceIsRight(margin: TimeInterval) -> Bool {
        guard let silence else { return false }
        return abs(silence.endsAt.timeIntervalSince(wantedEnd(margin: margin))) <= 1
    }

    /// Whether the file has this silence on record, as the one that stands or as one to end.
    func knows(_ id: String) -> Bool {
        silence?.id == id || old.contains { $0.id == id }
    }

    /// How long a note counts as a request that is still on its way: longer than a request can take.
    public static let onItsWay: TimeInterval = 30

    /// Whether Grafana has, or may have, a silence that the file knows of. A note that is seconds old is a request
    /// on its way, and says nothing yet. One without its time, or with a time ahead of the clock, does.
    public func mayHaveASilence(_ now: Date) -> Bool {
        silence != nil || !old.isEmpty || unsure.contains { note in
            guard let noted = note.noted else { return true }
            return !(0..<PauseState.onItsWay).contains(now.timeIntervalSince(noted))
        }
    }
}

/// The pause, used by both programs. pause.json is changed only under the lock on the state folder,
/// and it is deleted only by `tend`, under the lock on silence.lock.
public enum Pause {
    public static let maxDays = 365
    /// How long after a request without an answer "Grafana has no such silence" isn't believed yet:
    /// the request can still be completed after the client gave up on it.
    public static let settleAfter: TimeInterval = 120

    /// A whole number of days from 1 to `maxDays`, as the window "Pause Backups" has it in its field. Else nil.
    public static func days(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ ("0"..."9").contains($0) }), let days = Int(trimmed),
              (1...maxDays).contains(days) else { return nil }
        return days
    }

    public static func read(store: StateStore) -> PauseState? {
        store.read(PauseState.self, from: store.pauseFile)
    }

    /// Changes pause.json under the lock on the state folder. `body` gets the file as it is now and says
    /// whether it stays. Returns false if there was no file, or if the change couldn't be written.
    @discardableResult
    private static func change(store: StateStore, lockPatience: TimeInterval, _ body: (inout PauseState) -> Bool) -> Bool {
        // No file, no pause: nothing to lock for. Both programs ask this often, also before the state folder exists.
        guard FileManager.default.fileExists(atPath: store.pauseFile.path) else { return false }
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        defer { lock?.unlock() }
        guard var state = read(store: store) else { return false }
        let before = state
        if body(&state) {
            // Nothing changed, nothing written: every write wakes whoever watches the folder.
            return state == before || (try? store.write(state, to: store.pauseFile)) != nil
        }
        store.remove(store.pauseFile)
        return true
    }

    /// Starts a pause of that many days, each 24 hours. False if one is on.
    /// What an earlier pause that is still on file knows of Grafana is handed on: its silences are to be
    /// ended, and those it isn't sure of are still to be settled.
    public static func start(days: Int, store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> Bool {
        // The folder first: without it the lock could never be had, and the click would wait for nothing.
        guard (try? store.makeFolder()) != nil else { return false }
        let lock = FileLock.lock(at: store.sharedLockFile, patience: lockPatience)
        defer { lock?.unlock() }
        let before = read(store: store)
        if let before, before.isOn(now) { return false }
        let inherited = (before?.old ?? []) + [before?.silence].compactMap { $0 }
        let state = PauseState(started: now, ends: now.addingTimeInterval(TimeInterval(days) * 86400), old: inherited,
                               unsure: before?.unsure ?? [])
        do {
            try store.write(state, to: store.pauseFile)
            return true
        } catch {
            return false
        }
    }

    /// Ends a pause that is on. True for the one caller that ended it, who then starts the sets.
    /// If the change couldn't be written, nobody ended it.
    public static func end(store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> Bool {
        var ended = false
        let written = change(store: store, lockPatience: lockPatience) { state in
            if state.isOn(now) {
                state.ended = now
                ended = true
            }
            return true
        }
        return ended && written
    }

    /// Marks a pause that has run out as ended. True for the one caller that noticed, who then starts the sets.
    /// If the change couldn't be written, nobody noticed: otherwise the sets would be started at every look.
    public static func finishIfOver(store: StateStore, now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience) -> Bool {
        var noticed = false
        let written = change(store: store, lockPatience: lockPatience) { state in
            if state.isOverAndUnnoticed(now) {
                state.ended = state.ends
                noticed = true
            }
            return true
        }
        return noticed && written
    }

    static func pausedComment(host: String, until: Date) -> String {
        "Backups paused in ResticBar on \(host) until \(stamp(until))"
    }

    static func endedComment(host: String, until: Date) -> String {
        "The pause in ResticBar on \(host) ended. Silenced until \(stamp(until))"
    }

    private static func stamp(_ time: Date) -> String {
        TimeText.stamp(time, zone: TimeZone(identifier: "UTC")!) + " UTC"
    }

    /// Whether a round of `tend` would ask Grafana something or change the file. The menu bar item looks here before it has
    /// the helper do a round: through a pause of days whose silence stands there is nothing to do.
    public static func needsTending(_ state: PauseState, grafana: Settings.Grafana?, now: Date) -> Bool {
        if state.isOverAndUnnoticed(now) { return false }
        guard let grafana else {
            // Without Grafana a round asks nothing. It drops what has passed, and deletes the file of a pause that has ended,
            // unless the file is the record of a silence that is still ahead.
            if state.trouble != nil || state.old.contains(where: { $0.endsAt <= now }) || state.unsure.contains(where: { $0.endsAt <= now }) { return true }
            guard state.ended != nil else { return false }
            if let silence = state.silence, silence.endsAt <= now { return true }
            let tooLong = (state.silence?.endsAt ?? now) > now && !state.silenceIsRight(margin: 0) && state.ended != state.ends
            return state.old.isEmpty && state.unsure.isEmpty && !tooLong
        }
        // After its end the file is only there because something is left to do.
        if state.ended != nil || state.trouble != nil || !state.old.isEmpty || !state.unsure.isEmpty { return true }
        let margin = TimeInterval(grafana.silenceMarginMinutes) * 60
        return state.wantedEnd(margin: margin) > now && !state.silenceIsRight(margin: margin)
    }

    /// The work on the pause's silences: one round. It settles the silences it isn't sure of, makes the
    /// one that should stand, ends the ones that are left over, and deletes pause.json when nothing is
    /// left to do. Only one process does this at a time. `say` gets a line for the log.
    public static func tend(grafana: Settings.Grafana?, secrets: SecretStore, host: String, store: StateStore, transport: WebTransport,
                            now: Date, lockPatience: TimeInterval = AlertPolicy.lockPatience, say: (String) -> Void) {
        guard let silenceLock = FileLock.tryLock(at: store.silenceLockFile) else { return }
        defer { silenceLock.unlock() }
        guard let first = read(store: store) else { return }
        // Nobody has started the sets after this pause yet: `finishIfOver` has to see the file first.
        if first.isOverAndUnnoticed(now) { return }

        guard let grafana else {
            // Nothing can be asked of Grafana. The file stays while it knows of a silence that is still ahead.
            change(store: store, lockPatience: lockPatience) { current in
                current.old.removeAll { $0.endsAt <= now }
                current.unsure.removeAll { $0.endsAt <= now }
                current.trouble = nil
                guard current.ended != nil else { return true }
                if let silence = current.silence, silence.endsAt <= now { current.silence = nil }
                // A pause that ran out leaves its silence as it is: it ends by itself at the right time.
                let tooLong = current.silence != nil && !current.silenceIsRight(margin: 0) && current.ended != current.ends
                return !current.old.isEmpty || !current.unsure.isEmpty || tooLong
            }
            return
        }

        let client = GrafanaClient(settings: grafana, secrets: secrets, transport: transport)
        let margin = TimeInterval(grafana.silenceMarginMinutes) * 60
        let pause = first.started
        var failure: String?

        // 1. Silences that may have been made: Grafana is asked for each by its comment. Until each is
        // settled nothing is made, so that no second silence can stand beside one nobody knows of.
        var unsettled = false
        for entry in first.unsure where entry.endsAt > now {
            switch client.findSilences(comment: entry.comment) {
            case .failure(let why):
                failure = failure ?? "Asking for a silence whose making got no answer: \(why.text)"
            case .success(let found):
                let known = read(store: store)
                let unknown = found.filter { !(known?.knows($0.id) ?? false) }
                // So soon after the request, Grafana may still complete it: the note stays for now, whatever the
                // list has, since another silence can have its comment. A note without its time, or with a time
                // ahead of the clock, is believed at once.
                let young = entry.noted.map { (0..<settleAfter).contains(now.timeIntervalSince($0)) } ?? false
                if young { unsettled = true }
                if unknown.isEmpty, young { continue }
                var taken: [String] = []
                let written = change(store: store, lockPatience: lockPatience) { current in
                    if !young { current.unsure.removeAll { $0 == entry } }
                    for silence in unknown where !current.knows(silence.id) {
                        // It is the one that should stand, if it ends when that one should and no such one stands.
                        let wanted = current.wantedEnd(margin: margin)
                        if current.started == pause, abs(silence.endsAt.timeIntervalSince(wanted)) <= 1, !current.silenceIsRight(margin: margin) {
                            if let standing = current.silence { current.old.append(standing) }
                            current.silence = silence
                        } else {
                            current.old.append(silence)
                        }
                        taken.append(silence.id)
                    }
                    return true
                }
                if written {
                    taken.forEach { say("silence taken over: \($0)") }
                } else {
                    // Nothing was taken over: the note is still on file, and nothing is made beside it.
                    failure = failure ?? "The pause's file couldn't be written, so what Grafana answered about a silence that may stand wasn't kept"
                }
            }
        }

        // 2. The silence that should stand ends a margin after the pause's end. While that time is ahead
        // and no such silence is on record, one is made; a longer one that stood until then is one to end.
        if failure == nil, !unsettled, let state = read(store: store), state.started == pause {
            let wanted = state.wantedEnd(margin: margin)
            if wanted > now, !state.silenceIsRight(margin: margin) {
                let comment = state.ended == nil ? pausedComment(host: host, until: state.ends) : endedComment(host: host, until: wanted)
                let entry = PauseState.Unsure(comment: comment, endsAt: wanted, noted: now)
                // Before the request: if its answer never comes, this is what is left to go by.
                // No note, no request: a new pause may have begun in this instant.
                var noted = false
                let written = change(store: store, lockPatience: lockPatience) { current in
                    guard current.started == pause else { return true }
                    current.unsure.append(entry)
                    noted = true
                    return true
                }
                if noted, !written {
                    failure = "The pause's file couldn't be written, so no silence was made"
                } else if noted {
                    switch client.makeSilence(from: now, to: wanted, comment: comment) {
                    case .success(let made):
                        say("silence made: \(made.id), until \(stamp(made.endsAt))")
                        let kept = change(store: store, lockPatience: lockPatience) { current in
                            current.unsure.removeAll { $0.comment == entry.comment && $0.endsAt == entry.endsAt }
                            if current.started == pause, current.silence == state.silence {
                                if let standing = current.silence { current.old.append(standing) }
                                current.silence = made
                                // In the same write: a reader that looks between this write and the round's
                                // last one must not find the silence together with the trouble of not having it.
                                current.trouble = nil
                            } else {
                                // The pause it was made for is gone: it is one to end.
                                current.old.append(made)
                            }
                            return true
                        }
                        if !kept {
                            // No file to keep it in: it must not stand without a record.
                            if case .success = client.endSilence(id: made.id) {
                                say("silence ended: \(made.id)")
                                failure = "The pause's file couldn't be written, so the silence that was made was ended again"
                            } else {
                                failure = "The pause's file couldn't be written, and the silence \(made.id) that was made couldn't be ended"
                            }
                        }
                    case .failure(let why):
                        failure = (state.ended == nil ? "Making the silence: " : "Making the silence for the time after the pause: ") + why.text
                        // A refusal is an answer: nothing was made. Anything else leaves the note in the file.
                        if let status = why.status, (400..<500).contains(status) {
                            change(store: store, lockPatience: lockPatience) { current in
                                current.unsure.removeAll { $0.comment == entry.comment && $0.endsAt == entry.endsAt }
                                return true
                            }
                        }
                    }
                }
            } else if wanted <= now, state.ended != nil, let standing = state.silence, standing.endsAt > now {
                // Too late for a short one: the long one is ended.
                change(store: store, lockPatience: lockPatience) { current in
                    if current.started == pause, current.silence == standing {
                        current.old.append(standing)
                        current.silence = nil
                    }
                    return true
                }
            }
        }

        // 3. The ones that are left over are ended: only once the silence that should stand does, or its
        // time has passed. So the alert is never unsilenced in between, also not for a pause that began
        // or ended during this round. The file is read again before each.
        if failure == nil, !unsettled {
            for old in read(store: store)?.old ?? [] {
                guard let current = read(store: store),
                      current.wantedEnd(margin: margin) <= now || current.silenceIsRight(margin: margin) else { break }
                if old.endsAt > now {
                    if case .failure(let why) = client.endSilence(id: old.id) {
                        failure = "Ending an old silence: \(why.text)"
                        break
                    }
                    say("silence ended: \(old.id)")
                }
                change(store: store, lockPatience: lockPatience) { current in
                    current.old.removeAll { $0.id == old.id }
                    return true
                }
            }
        }

        // 4. What the round leaves: the trouble, or none, and no file when nothing is left to do.
        // Said once, not at every round for as long as it lasts.
        if let failure, read(store: store)?.trouble?.text != failure { say("the silence in Grafana: \(failure)") }
        change(store: store, lockPatience: lockPatience) { current in
            // What has passed its own end can't stand any more, whether Grafana was reached or not.
            current.old.removeAll { $0.endsAt <= now }
            current.unsure.removeAll { $0.endsAt <= now }
            if let failure {
                current.trouble = PauseState.Trouble(since: current.trouble?.since ?? now, last: now, text: failure)
            } else if !unsettled || current.silenceIsRight(margin: margin) {
                current.trouble = nil
            }
            // Else a note waits to be settled and the right silence doesn't stand: the alert may not be silenced,
            // so the trouble on file stays as it is, with the words of the last request that failed.
            guard current.ended != nil, current.old.isEmpty, current.unsure.isEmpty else { return true }
            // A pause that has ended needs its file until the right silence stands, or its time has passed.
            let wanted = current.wantedEnd(margin: margin)
            if wanted > now { return !current.silenceIsRight(margin: margin) }
            return (current.silence?.endsAt ?? now) > now
        }
    }
}
