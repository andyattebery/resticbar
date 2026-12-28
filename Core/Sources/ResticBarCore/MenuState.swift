import Foundation

/// What the menu bar item shows. It is made from `StatusInputs` alone: no files, no clock of its own.
public struct MenuState: Equatable {
    public enum Icon: String, Equatable {
        case idle
        case backingUp = "backing up"
        case problem
        case paused
    }

    /// The whole of a problem, for the window behind "Show…".
    public struct Detail: Equatable {
        public var title: String
        /// Since when a set's failure is on.
        public var since: Date?
        /// When the last run that failed ended.
        public var lastTried: Date?
        public var text: String
        public var unreadable: [LastResult.UnreadableItem]
        /// How many more items couldn't be read than the record keeps.
        public var more: Int
    }

    public struct Problem: Equatable, Identifiable {
        public enum Kind: Equatable {
            case settings
            /// The owner switched the app's background activity off in System Settings.
            case switchedOff
            case notScheduled
            case failure
            /// The pause's silence in Grafana couldn't be set, shortened or ended.
            case silence
            /// A check of the server's own jobs is down, or isn't listed.
            case server
        }

        public var id: String
        public var kind: Kind
        public var text: String
        public var detail: Detail
    }

    public struct SetLine: Equatable, Identifiable {
        public var id: String
        public var text: String
    }

    public enum Action: Equatable {
        case cancel
        case backUpNow(enabled: Bool)
    }

    /// The menu's row for the pause.
    public enum PauseRow: Equatable {
        /// "Pause for…", with these lengths in days and a field for any other.
        case offer([Int])
        /// "End Pause".
        case end
        case none
    }

    /// The one line for the server's own jobs, with the whole of it for the window behind "Show…".
    public struct ServerLine: Equatable {
        public var text: String
        public var detail: Detail
    }

    /// A plain line for a set's files of Apple's own that macOS kept closed in its last run, with the whole of it
    /// for the window behind "Show…". Never a problem.
    public struct FilesLine: Equatable, Identifiable {
        public var id: String
        public var text: String
        public var detail: Detail
    }

    public var icon: Icon
    /// The first line: while a backup runs or waits, or while a pause is on.
    public var headline: String?
    public var setLines: [SetLine]
    public var problems: [Problem]
    public var serverLine: ServerLine?
    public var applesOwnLines: [FilesLine]
    public var notes: [String]
    /// nil while a pause is on and nothing runs: no backup can be started then.
    public var action: Action?
    public var pauseRow: PauseRow

    /// What the menu bar item shows before it has read anything.
    public static let starting = MenuState(icon: .idle, headline: nil, setLines: [], problems: [], serverLine: nil,
                                           applesOwnLines: [], notes: [],
                                           action: .backUpNow(enabled: false), pauseRow: .none)

    public static let settingsText = "The settings file is wrong"
    public static let switchedOffText = "ResticBar's background activity is switched off in System Settings"
    public static let notSilencedText = "The alert isn't silenced"
    public static let silenceNotRightText = "The alert's silence isn't as it should be"
    public static let phoneNote = "A message for the phone hasn't been sent yet"

    public static func make(_ inputs: StatusInputs, now: Date, calendar: Calendar, locale: Locale) -> MenuState {
        let sets = inputs.sets
        let order = Dictionary(uniqueKeysWithValues: sets.enumerated().map { ($1.name, $0) })
        func title(_ name: String) -> String { sets.first { $0.name == name }?.title ?? name }
        // The settings' order, then by name for a run whose set the settings don't have.
        let runs = inputs.liveRuns.sorted {
            let a = order[$0.set] ?? Int.max, b = order[$1.set] ?? Int.max
            return a != b ? a < b : $0.set < $1.set
        }

        var headline: String?
        if let running = runs.first(where: { $0.phase == .running }) {
            if let progress = running.progress {
                headline = "Backing up \(title(running.set)): \(TimeText.percent(progress.percentDone))%"
                if let seconds = progress.secondsRemaining, seconds > 0 {
                    headline! += ", " + TimeText.timeLeft(seconds: seconds)
                }
            } else {
                headline = "Backing up \(title(running.set)): starting"
            }
        } else if let waiting = runs.first {
            headline = "\(title(waiting.set)) waits for its turn"
        } else if let pause = inputs.pause, pause.isOn(now) {
            headline = "Paused until \(TimeText.until(pause.ends, now: now, calendar: calendar, locale: locale))"
        } else if let finishing = sets.first(where: { inputs.finishing.contains($0.name) }) {
            headline = "\(finishing.title): finishing its last run"
        }
        let someoneRuns = runs.contains { $0.phase == .running }

        var setLines: [SetLine] = []
        for set in sets {
            var text = "\(set.title): "
            let listed = inputs.repository?.sets[set.name]?.time
            let lastOk = inputs.lastResults[set.name]?.lastOk
            // A good backup that the repository hasn't been asked about since.
            if let lastOk, inputs.repository?.askFailed != nil, lastOk > (inputs.repository?.asked ?? .distantPast) {
                text += TimeText.time(lastOk, now: now, calendar: calendar, locale: locale) + " (this Mac's record)"
            } else if let listed {
                text += TimeText.time(listed, now: now, calendar: calendar, locale: locale)
            } else {
                text += "no backup yet"
            }
            if someoneRuns, runs.contains(where: { $0.set == set.name && $0.phase == .waiting }) {
                text += " · waits for its turn"
            }
            setLines.append(SetLine(id: set.name, text: text))
        }

        var problems: [Problem] = []
        if case .wrong(let wrong) = inputs.settings {
            problems.append(Problem(id: "settings", kind: .settings, text: settingsText,
                                    detail: Detail(title: settingsText, text: wrong.joined(separator: "\n"), unreadable: [], more: 0)))
        } else {
            let switchedOff = Set(inputs.jobs.filter { $0.background == .requiresApproval }.map { $0.set })
            if !switchedOff.isEmpty {
                problems.append(Problem(id: "switched-off", kind: .switchedOff, text: switchedOffText, detail: Detail(
                    title: switchedOffText,
                    text: "A backup's job is switched off in System Settings' Background App Activity list, where the jobs "
                        + "are listed as resticbar-helper or ResticBar. No backup of it starts until it is switched on again there.",
                    unreadable: [], more: 0)))
            }
            for job in inputs.jobs where !switchedOff.contains(job.set) && !(job.loaded && job.fileExists) {
                let text = "\(title(job.set)) isn't scheduled"
                problems.append(Problem(id: "not-scheduled-\(job.set)", kind: .notScheduled, text: text, detail: Detail(
                    title: text,
                    text: "This backup's launchd job isn't loaded, or its job file is gone, so nothing starts it on schedule. "
                        + "An installer writes and loads the jobs with `resticbar-helper jobs write` and `jobs load`.",
                    unreadable: [], more: 0)))
            }
            for set in sets {
                guard let failure = inputs.alerts.sets[set.name], failure.result.outcome != .badSettings else { continue }
                let text = "\(set.title): \(ProblemText.line(for: failure.result))"
                let result = failure.result
                problems.append(Problem(id: "failure-\(set.name)", kind: .failure, text: text, detail: Detail(
                    title: text, since: failure.since, lastTried: result.ended,
                    text: result.message.isEmpty ? ProblemText.message(for: result) : result.message,
                    unreadable: result.unreadable.items, more: max(0, result.unreadable.count - result.unreadable.items.count))))
            }
            if let pause = inputs.pause, let trouble = pause.trouble {
                // With no silence that the file knows of, the alert isn't silenced. With one, the trouble
                // is with setting it right: too long, or not known for sure.
                let text = pause.mayHaveASilence(now) ? silenceNotRightText : notSilencedText
                problems.append(Problem(id: "silence", kind: .silence, text: text, detail: Detail(
                    title: text, since: trouble.since, lastTried: trouble.last,
                    text: trouble.text + "\nResticBar tries again every 30 seconds while it runs, and whenever a backup is started. "
                        + "After a request that got no answer, it first asks for two minutes whether the silence was made after all.",
                    unreadable: [], more: 0)))
            }
            for check in inputs.server?.checks ?? [] where check.status == .down {
                let text = "Server: \(check.name) is down"
                let last = check.lastPing.map { " Its last report was \(TimeText.time($0, now: now, calendar: calendar, locale: locale))." } ?? " It has never reported."
                problems.append(Problem(id: "server-down-\(check.name)", kind: .server, text: text, detail: Detail(
                    title: text, text: "Healthchecks calls this check down: its job reported a failure, or its report is overdue." + last,
                    unreadable: [], more: 0)))
            }
            for name in inputs.server?.missing ?? [] {
                let text = "Server: no check called \(name)"
                problems.append(Problem(id: "server-missing-\(name)", kind: .server, text: text, detail: Detail(
                    title: text, text: "The settings name this check, and Healthchecks lists none of that name.", unreadable: [], more: 0)))
            }
        }

        let settingsRight: Bool = { if case .ok = inputs.settings { return true } else { return false } }()
        let paused = inputs.pause?.isOn(now) ?? false

        var serverLine: ServerLine?
        if settingsRight, let server = inputs.server, server.asked != nil {
            let passed = server.checks.filter { $0.status == .up }
            let named = server.checks.count + server.missing.count
            var text = passed.count == named ? "Server: checks passed" : "Server: \(passed.count) of \(named) checks passed"
            if let newest = passed.compactMap({ $0.lastPing }).max() {
                text += ", " + TimeText.time(newest, now: now, calendar: calendar, locale: locale)
            }
            var lines = server.checks.map { check -> String in
                var line = "\(check.name): \(serverWord(check.status))"
                if let last = check.lastPing { line += ", last report " + TimeText.time(last, now: now, calendar: calendar, locale: locale) }
                if check.started { line += ", running now" }
                return line
            }
            lines += server.missing.map { "\($0): Healthchecks lists no check of this name" }
            if let asked = server.asked { lines.append("Healthchecks answered \(TimeText.time(asked, now: now, calendar: calendar, locale: locale)).") }
            serverLine = ServerLine(text: text, detail: Detail(title: text, text: lines.joined(separator: "\n"), unreadable: [], more: 0))
        }

        // The sets are the settings' own, so with wrong settings there is no such line.
        var applesOwnLines: [FilesLine] = []
        for set in sets {
            guard let result = inputs.lastResults[set.name], result.applesOwn.count > 0 else { continue }
            let text = "\(set.title): \(ProblemText.applesOwnLine(count: result.applesOwn.count))"
            let ended = TimeText.time(result.ended, now: now, calendar: calendar, locale: locale)
            applesOwnLines.append(FilesLine(id: "apples-own-\(set.name)", text: text, detail: Detail(
                title: text, text: ProblemText.applesOwnDetail(ended: ended), unreadable: result.applesOwn.items,
                more: max(0, result.applesOwn.count - result.applesOwn.items.count))))
        }

        // A set that no clock starts: said plainly, and never a problem. "<Title> isn't scheduled" is the problem
        // line for a set that launchd has no job for.
        var notes = sets.filter { $0.schedule.isEmpty }.map { "\($0.title) has no schedule: nothing starts it by itself" } + inputs.notes
        if case .ok(let settings) = inputs.settings, settings.pushover != nil, !inputs.alerts.unsent.isEmpty {
            notes.append(phoneNote)
        }
        if settingsRight, let since = inputs.server?.askFailed {
            notes.append("Server: no answer from Healthchecks since \(TimeText.time(since, now: now, calendar: calendar, locale: locale))")
        }

        let icon: Icon = !runs.isEmpty ? .backingUp : paused ? .paused : (problems.isEmpty ? .idle : .problem)
        // While a helper is finishing, launchd would start no new run of its set, and a click would do nothing.
        let action: Action? = !runs.isEmpty ? .cancel
            : paused ? nil
            : .backUpNow(enabled: settingsRight && inputs.finishing.isEmpty && inputs.jobs.contains { $0.loaded })
        var pauseRow = PauseRow.none
        if paused {
            pauseRow = .end
        } else if case .ok(let settings) = inputs.settings {
            pauseRow = .offer(settings.pauseChoicesDays)
        }
        return MenuState(icon: icon, headline: headline, setLines: setLines, problems: problems, serverLine: serverLine,
                         applesOwnLines: applesOwnLines, notes: notes, action: action, pauseRow: pauseRow)
    }

    /// A check's state in the menu's words.
    static func serverWord(_ status: ServerCheck.Status) -> String {
        switch status {
        case .up: return "passed"
        case .down: return "down"
        case .grace: return "late"
        case .paused: return "paused"
        case .new: return "no report yet"
        case .unknown: return "unknown"
        }
    }

    /// A length of a pause, as the menu offers it.
    public static func daysText(_ days: Int) -> String {
        days == 1 ? "1 day" : "\(days) days"
    }

    /// The menu's words on one line, for the log. Of the first line only a pause's is in it: a running
    /// backup's percentage would change it every second.
    public var logLine: String {
        var parts = [icon.rawValue]
        if let headline, headline.hasPrefix("Paused until ") { parts.append(headline) }
        parts += setLines.map { $0.text } + problems.map { "! " + $0.text }
        if let serverLine { parts.append(serverLine.text) }
        parts += applesOwnLines.map { $0.text } + notes
        switch action {
        case .cancel: parts.append("Cancel Backup")
        case .backUpNow(let enabled): parts.append(enabled ? "Back Up Now" : "Back Up Now (can't be clicked)")
        case nil: break
        }
        switch pauseRow {
        case .offer(let days): parts.append("Pause for… " + days.map(String.init).joined(separator: ", "))
        case .end: parts.append("End Pause")
        case .none: break
        }
        return "menu: " + parts.joined(separator: " | ")
    }
}

extension MenuState.Detail {
    init(title: String, text: String, unreadable: [LastResult.UnreadableItem], more: Int) {
        self.init(title: title, since: nil, lastTried: nil, text: text, unreadable: unreadable, more: more)
    }
}
