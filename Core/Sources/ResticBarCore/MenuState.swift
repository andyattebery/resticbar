import Foundation

/// What the menu bar item shows. It is made from `StatusInputs` alone: no files, no clock of its own.
public struct MenuState: Equatable {
    public enum Icon: String, Equatable {
        case idle
        case backingUp = "backing up"
        case problem
        case paused
    }

    /// The whole of a line of the menu, for the window "Details".
    public struct Detail: Equatable {
        /// A page of System Settings that the window has a button for.
        public enum Page: String, Equatable, CaseIterable {
            case backgroundActivity
            case fullDiskAccess
            case notifications
        }

        /// One of the server's checks, as a row of a table.
        public struct Check: Equatable, Identifiable {
            public var name: String
            public var state: String
            /// When it last reported. Empty when it never did, or isn't known.
            public var lastReport: String
            public var id: String { name }
        }

        /// What is the matter, in a sentence of its own: what it is about is the window's title (`windowTitle`).
        public var title: String
        /// Whether this is a problem, and not only something to know.
        public var isProblem: Bool
        /// Since when a set's failure is on.
        public var since: Date?
        /// When the last run that failed ended.
        public var lastTried: Date?
        /// When Healthchecks last answered.
        public var checked: Date?
        /// The explanation. Empty where the rows say it all.
        public var text: String
        /// What is wrong with the settings, one entry for each mistake.
        public var list: [String]
        public var checks: [Check]
        public var unreadable: [LastResult.UnreadableItem]
        /// How many more items couldn't be read than the record keeps.
        public var more: Int
        public var button: Page?

        /// Whether it has rows to show, beside its text.
        public var hasRows: Bool { !list.isEmpty || !checks.isEmpty || !unreadable.isEmpty }
    }

    /// What the window "Details" shows for the line it was opened with, as things are now.
    public enum Details: Equatable {
        /// Nothing has been read yet.
        case reading
        case detail(Detail)
        /// What it was opened with is gone. With the set's line, when it was about one.
        case gone(text: String, set: SetLine?)

        /// Whether what the window was opened with is over, and not only gone.
        public var isOver: Bool {
            if case .gone(MenuState.overText, _) = self { return true }
            return false
        }
    }

    public struct Problem: Equatable, Identifiable {
        public enum Kind: Equatable {
            case settings
            /// The owner switched the app's background activity off in System Settings.
            case switchedOff
            case notScheduled
            /// launchd has another schedule than the settings.
            case scheduleNotLoaded
            case failure
            /// A start of the set's schedule has passed, and no run has ended since.
            case overdue
            /// The pause's silence in Grafana couldn't be set, shortened or ended.
            case silence
            /// A check of the server's own jobs is down, or isn't listed.
            case server
        }

        public var id: String
        public var kind: Kind
        public var text: String
        public var detail: Detail
        /// The sets it is about, by name.
        public var sets: [String] = []

        /// The set whose schedule can be loaded anew in the settings window. A click on the line opens it there.
        public var setToSchedule: String? { [.notScheduled, .scheduleNotLoaded].contains(kind) ? sets.first : nil }
    }

    public struct SetLine: Equatable, Identifiable {
        public var id: String
        public var title: String
        /// When its last backup was, or that there is none.
        public var lastBackup: String
        public var text: String
    }

    public enum Action: Equatable {
        case cancel
        case backUpNow(enabled: Bool)
    }

    /// The menu's row for the pause.
    public enum PauseRow: Equatable {
        /// "Pause For", with these lengths in days and a window for any other.
        case offer([Int])
        /// "End Pause".
        case end
        case none
    }

    /// The one line for the server's own jobs, with the whole of it for the window "Details".
    public struct ServerLine: Equatable {
        public var text: String
        public var detail: Detail
    }

    /// A plain line for a set's files of Apple's own that macOS kept closed in its last run, with the whole of it
    /// for the window "Details". Never a problem.
    public struct FilesLine: Equatable, Identifiable {
        public var id: String
        public var text: String
        public var detail: Detail
    }

    /// The menu's one line about a restore. A click on it opens the window with the backups.
    public enum RestoreLine: Equatable {
        /// One runs: its line, with "Cancel Restore" beside it, which asks first once files are being written.
        case running(String, cancelAsksFirst: Bool)
        /// One into a new folder didn't finish. The window has "Finish Restore" and "Leave Unfinished".
        case unfinished
        /// The record of one can't be read: a restore may not have finished, and nobody can say which. The window has "Put Aside".
        case unreadableRecord
        /// How the last one ended.
        case last(String)

        public var text: String {
            switch self {
            case .running(let text, _), .last(let text): return text
            case .unfinished: return MenuState.unfinishedRestoreText
            case .unreadableRecord: return RestoreNotice.unreadableTitle
            }
        }

        /// The item's title: it opens a window, so it ends in "…", which takes the place of a sentence's period.
        public var title: String {
            (text.hasSuffix(".") ? String(text.dropLast()) : text) + "…"
        }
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
    /// A backup runs or waits, or a helper is still at work on one: the settings that a run goes by can't be changed.
    public var isBusy = false
    /// There is a pause file: Grafana has silences that the app has to end, so its settings can't be changed.
    public var hasOpenSilence = false
    /// A restore that runs, else one that didn't finish, else the last one's end. It never changes the icon.
    public var restoreLine: RestoreLine?
    /// What stands behind the plain line about notifications, when that is one of `notes`.
    public var notificationsDetail: Detail?
    /// What the window "Details" shows for a problem that is gone, by its identifier, where it isn't simply over.
    var instead: [String: Details] = [:]

    /// What the menu bar item shows before it has read anything.
    public static let starting = MenuState(icon: .idle, headline: nil, setLines: [], problems: [], serverLine: nil,
                                           applesOwnLines: [], notes: [],
                                           action: .backUpNow(enabled: false), pauseRow: .none)

    public static let settingsText = "The settings are wrong"
    public static let switchedOffText = "ResticBar's background activity is switched off in System Settings"
    static let tryAgainText = "Try Again in Settings, beside the backup's schedule, loads it."
    public static let unfinishedRestoreText = "A restore didn't finish"
    public static let notSilencedText = "The alert isn't silenced"
    public static let silenceNotRightText = "The alert's silence isn't as it should be"
    public static let phoneNote = "A message for the phone hasn't been sent yet"
    public static let silenceNotTendedNote = "The alert's silence couldn't be looked after"
    public static let notificationsOffText = "Notifications are switched off for ResticBar"

    /// How much of macOS's own words a line of the menu has room for: a long line makes the whole menu wide.
    static let maxErrorLength = 80
    public static func loginItemNote(error: String) -> String {
        "ResticBar couldn't be set to open at login: " + error.prefix(maxErrorLength) + (error.count > maxErrorLength ? "…" : "")
    }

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
                // It isn't done while it runs, though restic says 100% and more when files have grown since it counted them.
                headline = "Backing up \(title(running.set)): \(min(99, TimeText.percent(progress.percentDone)))%"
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
            let lastBackup: String
            let listed = inputs.repository?.sets[set.name]?.time
            let lastOk = inputs.lastResults[set.name]?.lastOk
            // A good backup that the repository hasn't been asked about since.
            if let lastOk, inputs.repository?.askFailed != nil, lastOk > (inputs.repository?.asked ?? .distantPast) {
                lastBackup = TimeText.time(lastOk, now: now, calendar: calendar, locale: locale) + " (this Mac's record)"
            } else if let listed {
                lastBackup = TimeText.time(listed, now: now, calendar: calendar, locale: locale)
            } else {
                lastBackup = "no backup yet"
            }
            var text = "\(set.title): \(lastBackup)"
            if someoneRuns, runs.contains(where: { $0.set == set.name && $0.phase == .waiting }) {
                text += " · waits for its turn"
            }
            setLines.append(SetLine(id: set.name, title: set.title, lastBackup: lastBackup, text: text))
        }

        let settingsRight: Bool = { if case .ok = inputs.settings { return true } else { return false } }()
        let paused = inputs.pause?.isOn(now) ?? false
        // While a helper is finishing, launchd would start no new run of its set, and a click would do nothing.
        let action: Action? = !runs.isEmpty ? .cancel
            : paused ? nil
            : .backUpNow(enabled: settingsRight && inputs.finishing.isEmpty && inputs.jobs.contains { $0.loaded })

        func sentence(_ words: String) -> String { words.prefix(1).uppercased() + words.dropFirst() }
        func overdueDetail(_ late: LateBackup) -> Detail {
            // Just after a wake, or after the app was opened, it is late and not yet overdue.
            Detail(title: late.overdue ? sentence(ProblemText.overdueLine) : "A backup is late",
                   text: ProblemText.overdueText(late, now: now, calendar: calendar, locale: locale)
                       + (action == .backUpNow(enabled: true) ? " Back Up Now starts it." : ""))
        }

        var problems: [Problem] = []
        if case .wrong(let wrong) = inputs.settings {
            problems.append(Problem(id: "settings", kind: .settings, text: settingsText,
                                    detail: Detail(title: settingsText, text: "No backup runs until these are corrected.", list: wrong)))
        } else {
            let switchedOff = Set(inputs.jobs.filter { $0.background == .requiresApproval }.map { $0.set })
            if !switchedOff.isEmpty {
                problems.append(Problem(id: "switched-off", kind: .switchedOff, text: switchedOffText, detail: Detail(
                    title: switchedOffText,
                    text: "A backup's job is switched off in System Settings' Background App Activity list, where the jobs "
                        + "are listed as resticbar-helper or ResticBar. No backup of it starts until it is switched on again there.",
                    button: .backgroundActivity), sets: sets.map { $0.name }.filter(switchedOff.contains)))
            }
            for job in inputs.jobs where !switchedOff.contains(job.set) && !(job.loaded && job.fileExists) {
                let text = "\(title(job.set)) isn't scheduled"
                problems.append(Problem(id: "not-scheduled-\(job.set)", kind: .notScheduled, text: text, detail: Detail(
                    title: text,
                    text: "This backup's launchd job isn't loaded, or its job file is gone, so nothing starts it on schedule. "
                        + MenuState.tryAgainText), sets: [job.set]))
            }
            for job in inputs.jobs where !switchedOff.contains(job.set) && job.loaded && job.fileExists && inputs.behind.contains(job.set) {
                let line = "its schedule isn't loaded"
                problems.append(Problem(id: "schedule-\(job.set)", kind: .scheduleNotLoaded, text: "\(title(job.set)): \(line)", detail: Detail(
                    title: sentence(line), text: "macOS still starts this backup by an earlier schedule. " + MenuState.tryAgainText), sets: [job.set]))
            }
            for set in sets {
                guard let failure = inputs.alerts.sets[set.name], failure.result.outcome != .badSettings else { continue }
                let line = ProblemText.line(for: failure.result)
                let result = failure.result
                problems.append(Problem(id: "failure-\(set.name)", kind: .failure, text: "\(set.title): \(line)", detail: Detail(
                    title: sentence(line), since: failure.since, lastTried: result.ended,
                    text: result.message.isEmpty || [.keychainRefused, .noFiles].contains(result.outcome) ? ProblemText.message(for: result) : result.message,
                    unreadable: result.unreadable.items, more: max(0, result.unreadable.count - result.unreadable.items.count),
                    button: result.outcome == .noFullDiskAccess ? .fullDiskAccess : nil), sets: [set.name]))
            }
            for set in sets {
                guard let late = inputs.late.first(where: { $0.set == set.name }), late.overdue else { continue }
                problems.append(Problem(id: "overdue-\(set.name)", kind: .overdue, text: "\(set.title): \(ProblemText.overdueLine)",
                                        detail: overdueDetail(late), sets: [set.name]))
            }
            if let pause = inputs.pause, let trouble = pause.trouble {
                // With no silence that the file knows of, the alert isn't silenced. With one, the trouble
                // is with setting it right: too long, or not known for sure.
                let text = pause.mayHaveASilence(now) ? silenceNotRightText : notSilencedText
                problems.append(Problem(id: "silence", kind: .silence, text: text, detail: Detail(
                    title: text, since: trouble.since, lastTried: trouble.last,
                    text: trouble.text + "\nResticBar tries again every 30 seconds while it runs, and whenever a backup is started. "
                        + "After a request that got no answer, it first asks for two minutes whether the silence was made after all.")))
            }
            for check in inputs.server?.checks ?? [] where check.status == .down {
                let line = "\(check.name) is down"
                let last = check.lastPing.map { " Its last report was \(TimeText.time($0, now: now, calendar: calendar, locale: locale))." } ?? " It has never reported."
                problems.append(Problem(id: "server-\(check.name)", kind: .server, text: "Server: \(line)", detail: Detail(
                    title: line, text: "Healthchecks calls this check down: its job reported a failure, or its report is overdue." + last)))
            }
            for name in inputs.server?.missing ?? [] {
                let line = "no check called \(name)"
                problems.append(Problem(id: "server-\(name)", kind: .server, text: "Server: \(line)", detail: Detail(
                    title: sentence(line), text: "The settings name this check, and Healthchecks lists none of that name.")))
            }
        }

        // What isn't in the menu any more and isn't over either.
        var instead: [String: Details] = [:]
        for (set, line) in zip(sets, setLines) {
            let late = inputs.late.first { $0.set == set.name }
            let phase = runs.first { $0.set == set.name }?.phase
            let last = inputs.lastResults[set.name]?.outcome
            instead["overdue-\(set.name)"] = phase == .running ? .gone(text: "A backup of \(set.title) is running now.", set: line)
                : phase == .waiting ? .gone(text: "A backup of \(set.title) waits for its turn.", set: line)
                : late != nil && paused ? .gone(text: "Backups are paused.", set: line)
                : late.map { .detail(overdueDetail($0)) }
                ?? (last == .cancelled ? .gone(text: "The last run was cancelled.", set: line) : nil)
            // The record of wrong settings has taken the place of an earlier failure's, and only a good run ends either.
            if inputs.alerts.sets[set.name]?.result.outcome == .badSettings {
                instead["failure-\(set.name)"] = .gone(text: "The settings are right again. The next backup shows whether this is over.", set: line)
            }
        }
        // Switched on again, and launchd doesn't have the jobs yet.
        if let unscheduled = problems.first(where: { $0.kind == .notScheduled }) { instead["switched-off"] = .detail(unscheduled.detail) }

        var serverLine: ServerLine?
        if settingsRight, let server = inputs.server, server.asked != nil {
            let passed = server.checks.filter { $0.status == .up }
            let named = server.checks.count + server.missing.count
            var line = passed.count == named ? "checks passed" : "\(passed.count) of \(named) checks passed"
            if let newest = passed.compactMap({ $0.lastPing }).max() {
                line += ", " + TimeText.time(newest, now: now, calendar: calendar, locale: locale)
            }
            let checks = server.checks.map { check in
                Detail.Check(name: check.name, state: serverWord(check.status) + (check.started ? ", running now" : ""),
                             lastReport: check.lastPing.map { TimeText.time($0, now: now, calendar: calendar, locale: locale) } ?? "")
            } + server.missing.map { Detail.Check(name: $0, state: "not listed by Healthchecks", lastReport: "") }
            serverLine = ServerLine(text: "Server: \(line)", detail: Detail(title: sentence(line), isProblem: false, checked: server.asked, text: "", checks: checks))
        }

        // The sets are the settings' own, so with wrong settings there is no such line.
        var applesOwnLines: [FilesLine] = []
        for set in sets {
            guard let result = inputs.lastResults[set.name], result.applesOwn.count > 0 else { continue }
            let line = ProblemText.applesOwnLine(count: result.applesOwn.count)
            let ended = TimeText.time(result.ended, now: now, calendar: calendar, locale: locale)
            applesOwnLines.append(FilesLine(id: "apples-own-\(set.name)", text: "\(set.title): \(line)", detail: Detail(
                title: line, isProblem: false, text: ProblemText.applesOwnDetail(ended: ended), unreadable: result.applesOwn.items,
                more: max(0, result.applesOwn.count - result.applesOwn.items.count))))
        }

        // A set that no clock starts: said plainly, and never a problem. "<Title> isn't scheduled" is the problem
        // line for a set that launchd has no job for.
        var notes = sets.filter { $0.schedule.isEmpty }.map { "\($0.title) has no schedule: nothing starts it by itself" } + inputs.notes
        if case .ok(let settings) = inputs.settings, settings.pushover, !inputs.alerts.unsent.isEmpty {
            notes.append(phoneNote)
        }
        if settingsRight, let since = inputs.server?.askFailed {
            notes.append("Server: no answer from Healthchecks since \(TimeText.time(since, now: now, calendar: calendar, locale: locale))")
        }

        let icon: Icon = !runs.isEmpty ? .backingUp : paused ? .paused : (problems.isEmpty ? .idle : .problem)
        var pauseRow = PauseRow.none
        if paused {
            pauseRow = .end
        } else if case .ok(let settings) = inputs.settings {
            pauseRow = .offer(settings.pauseChoicesDays)
        }
        let notificationsDetail = !notes.contains(notificationsOffText) ? nil
            : Detail(title: notificationsOffText, isProblem: false, text: "macOS shows none of ResticBar's messages on this Mac. A failed "
                + "or overdue backup still shows in the icon and in the menu.", button: .notifications)
        return MenuState(icon: icon, headline: headline, setLines: setLines, problems: problems, serverLine: serverLine,
                         applesOwnLines: applesOwnLines, notes: notes, action: action, pauseRow: pauseRow,
                         isBusy: !runs.isEmpty || !inputs.finishing.isEmpty, hasOpenSilence: inputs.pause != nil,
                         restoreLine: restoreLine(inputs),
                         notificationsDetail: notificationsDetail, instead: instead)
    }

    /// One line at most: a restore that runs comes before a record of one that didn't finish, which the helper keeps while
    /// it runs too, and that before the last one's end.
    static func restoreLine(_ inputs: StatusInputs) -> RestoreLine? {
        if let running = inputs.restore.running { return .running(running, cancelAsksFirst: inputs.restore.cancelAsksFirst) }
        if inputs.unfinishedRestore != nil { return .unfinished }
        if inputs.unreadableRestoreRecord != nil { return .unreadableRecord }
        return inputs.restore.last.map { .last($0) }
    }

    // MARK: - the window "Details"

    /// The identifiers that the window goes by, beside the problems' own.
    public static let serverID = "server"
    public static let notificationsID = "notifications"

    /// What the window shows for the line it was opened with. `read` is whether everything has been read once.
    public func details(for id: String?, read: Bool) -> Details {
        guard read else { return .reading }
        // Wrong settings are the only problem there is, whatever the window was opened for.
        if let settings = problems.first(where: { $0.kind == .settings }) { return .detail(settings.detail) }
        guard let id else { return .gone(text: MenuState.nothingText, set: nil) }
        if let problem = problems.first(where: { $0.id == id }) { return .detail(problem.detail) }
        if id == MenuState.serverID, let serverLine { return .detail(serverLine.detail) }
        if id == MenuState.notificationsID, let notificationsDetail { return .detail(notificationsDetail) }
        if let line = applesOwnLines.first(where: { $0.id == id }) { return .detail(line.detail) }

        // It is gone. The server's line and Apple's own files never were a problem, and of a check nothing is
        // known without an answer of Healthchecks.
        if id == MenuState.serverID || id.hasPrefix("apples-own-") || (id.hasPrefix("server-") && serverLine == nil) {
            return .gone(text: MenuState.nothingText, set: nil)
        }
        // Something else is wrong with the same set: "no longer a problem" would be false.
        let set = setLines.first { MenuState.setIDs($0.id).contains(id) }
        if let set, let other = problems.first(where: { $0.sets.contains(set.id) }) { return .detail(other.detail) }
        return instead[id] ?? .gone(text: MenuState.overText, set: set)
    }

    /// The window's title: what it is about. It goes by the identifier, so it stays when the matter itself is over.
    public func windowTitle(for id: String?, read: Bool) -> String {
        guard read else { return "ResticBar" }
        if problems.contains(where: { $0.kind == .settings }) { return "Settings" }
        guard let id else { return "ResticBar" }
        switch id {
        case "settings": return "Settings"
        case "switched-off": return "Background Activity"
        case "silence": return "Alert Silence"
        case MenuState.notificationsID: return "Notifications"
        case MenuState.serverID: return "Server Checks"
        default: break
        }
        if id.hasPrefix("server-") { return "Server Checks" }
        let set = setLines.first { MenuState.setIDs($0.id).contains(id) || id == "apples-own-\($0.id)" }
        return set.map { "\($0.title) Backup" } ?? "Backup"
    }

    static let overText = "This is no longer a problem."
    static let nothingText = "Nothing to show any more."

    /// The identifiers of the problems a set can have.
    private static func setIDs(_ set: String) -> [String] {
        ["failure-\(set)", "overdue-\(set)", "not-scheduled-\(set)", "schedule-\(set)"]
    }

    /// What a click on a notification about a set opens: its failure, else its overdue backup, else what the
    /// notification was about, which is over by now.
    public func detailID(set: String, overdue: Bool) -> String {
        let ids = ["failure-\(set)", "overdue-\(set)"]
        return ids.first { id in problems.contains { $0.id == id } } ?? ids[overdue ? 1 : 0]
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

    /// The same as an item of a menu, whose words begin with capitals.
    public static func daysTitle(_ days: Int) -> String {
        days == 1 ? "1 Day" : "\(days) Days"
    }

    /// The icon's name for VoiceOver, with its state.
    public var iconLabel: String {
        icon == .idle ? "ResticBar" : "ResticBar, \(icon.rawValue)"
    }

    /// The menu's words on one line, for the log. Of the first line only a pause's is in it: a running
    /// backup's percentage would change it every second.
    public var logLine: String {
        var parts = [icon.rawValue]
        if let headline, headline.hasPrefix("Paused until ") { parts.append(headline) }
        parts += setLines.map { $0.text } + problems.map { "! " + $0.text }
        if let serverLine { parts.append(serverLine.text) }
        parts += applesOwnLines.map { $0.text } + notes
        // Not a running one's: its count would change the line every second.
        switch restoreLine {
        case .unfinished, .unreadableRecord, .last: parts.append(restoreLine?.text ?? "")
        case .running, nil: break
        }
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
    init(title: String, isProblem: Bool = true, checked: Date? = nil, text: String, list: [String] = [], checks: [Check] = [],
         unreadable: [LastResult.UnreadableItem] = [], more: Int = 0, button: Page? = nil) {
        self.init(title: title, isProblem: isProblem, since: nil, lastTried: nil, checked: checked, text: text, list: list, checks: checks,
                  unreadable: unreadable, more: more, button: button)
    }

    init(title: String, since: Date, lastTried: Date, text: String, unreadable: [LastResult.UnreadableItem] = [], more: Int = 0,
         button: Page? = nil) {
        self.init(title: title, isProblem: true, since: since, lastTried: lastTried, text: text, list: [], checks: [],
                  unreadable: unreadable, more: more, button: button)
    }
}
