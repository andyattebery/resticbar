import Foundation

/// What the menu bar item shows. It is made from `StatusInputs` alone: no files, no clock of its own.
public struct MenuState: Equatable {
    public enum Icon: String, Equatable {
        case idle
        case backingUp = "backing up"
        case problem
        case paused
    }

    /// A page of System Settings.
    public enum Page: String, Equatable, CaseIterable {
        case backgroundActivity
        case fullDiskAccess
        case notifications
    }

    /// Where the settings window opens.
    public enum Place: Equatable {
        /// The pane that was shown last. With wrong settings there are no panes.
        case lastPane
        case general
        /// The pane "Backups", at this set.
        case backup(String)
    }

    /// What an alert's first button does.
    public enum Step: Equatable {
        /// The same as the menu's item: it starts every set.
        case backUpNow
        case settings(Place)
        case systemSettings(Page)

        public var title: String {
            switch self {
            case .backUpNow: return "Back Up Now"
            case .settings: return "Open Settings…"
            case .systemSettings: return "Open System Settings…"
            }
        }
    }

    /// A message, as macOS's own alert has it.
    public struct Alert: Equatable {
        /// What happened, in a sentence.
        public var title: String
        /// Why, in another one, or restic's own words.
        public var text: String
        /// What can be done about it, beside "Cancel". nil: nothing at the moment, and the alert has "OK" alone.
        public var step: Step?
    }

    /// What a click opens, on a line of the menu or on a notification.
    public enum Click: Equatable {
        case alert(Alert)
        /// The window with the files that the set's latest backup couldn't read.
        case files(set: String)
        case settings(Place)
        case systemSettings(Page)
        /// The window "Backups".
        case backups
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
            /// The pause script didn't work at the last pause's start or end.
            case pauseScript
        }

        public var id: String
        public var kind: Kind
        public var text: String
        public var click: Click
        /// The sets it is about, by name.
        public var sets: [String] = []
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

    /// A set's files of Apple's own that macOS kept closed in its last run: a row of the settings window, and a sheet with them. Never a
    /// problem, and not in the menu.
    public struct FilesLine: Equatable {
        /// The set's name.
        public var set: String
        public var text: String
        /// The sheet's title.
        public var title: String
        public var files: LastResult.Unreadable
    }

    /// The menu's one line about a restore. A click on it opens the window with the backups.
    public enum RestoreLine: Equatable {
        /// One runs: its line, with "Cancel Restore" beside it, which asks first once files are being written.
        case running(String, cancelAsksFirst: Bool)
        /// One into a new folder didn't finish. The window has "Resume Restore" and "Dismiss".
        case unfinished
        /// The record of one can't be read: a restore may not have finished, and nobody can say which. The window has "Dismiss".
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

        /// The item's title: it opens a window, so it ends in "…", once, and that takes the place of a sentence's period.
        public var title: String {
            (text.hasSuffix(".") || text.hasSuffix("…") ? String(text.dropLast()) : text) + "…"
        }
    }

    public var icon: Icon
    /// The first line: while a backup runs or waits, or while a pause is on.
    public var headline: String?
    public var setLines: [SetLine]
    public var problems: [Problem]
    /// Why a set's last ping failed, by the set's name. For the settings window alone: whoever waits for the ping says it too.
    public var failedPings: [String: String] = [:]
    /// For the settings window alone.
    public var applesOwnLines: [FilesLine]
    public var notes: [String]
    /// nil while a pause is on and nothing runs: no backup can be started then.
    public var action: Action?
    public var pauseRow: PauseRow
    /// A backup runs or waits, or a helper is still at work on one: the settings that a run goes by can't be changed.
    public var isBusy = false
    /// A restore that runs, else one that didn't finish, else the last one's end while nobody has seen it. It never changes the icon.
    public var restoreLine: RestoreLine?
    /// The alert for each set that is late, whether the menu says so already or not: for a click on a notification that said it.
    var late: [String: Alert] = [:]

    /// What the menu bar item shows before it has read anything.
    public static let starting = MenuState(icon: .idle, headline: nil, setLines: [], problems: [],
                                           applesOwnLines: [], notes: [],
                                           action: .backUpNow(enabled: false), pauseRow: .none)

    public static let settingsText = "Settings error"
    public static let switchedOffText = "Background App Activity is turned off"
    public static let unfinishedRestoreText = "Unfinished restore"
    public static let pauseScriptText = "Pause script failed"
    public static let phoneNote = "Pushover notification not sent yet"
    /// How long a message for the phone can wait before the menu says so.
    static let phonePatience: TimeInterval = 86400
    /// As `notes` and the log have it. The menu's item says what a click does.
    public static let notificationsOffText = "Notifications are turned off"
    public static let notificationsTitle = "Turn On Notifications…"
    static let noBackupYet = "no backup yet"

    /// How much of macOS's own words a line of the menu has room for: a long line makes the whole menu wide.
    static let maxErrorLength = 80
    public static func loginItemNote(error: String) -> String {
        "Open at Login couldn’t be turned on: " + error.prefix(maxErrorLength) + (error.count > maxErrorLength ? "…" : "")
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
                headline = "Preparing to back up \(title(running.set))…"
            }
        } else if let waiting = runs.first {
            headline = "Waiting to back up \(title(waiting.set))"
        } else if let pause = inputs.pause, pause.isOn(now) {
            headline = "Paused until \(TimeText.until(pause.ends, now: now, calendar: calendar, locale: locale))"
        } else if let finishing = sets.first(where: { inputs.finishing.contains($0.name) }) {
            headline = "Finishing backup of \(finishing.title)…"
        }
        let someoneRuns = runs.contains { $0.phase == .running }

        var setLines: [SetLine] = []
        for set in sets {
            let lastBackup = latestBackup(of: set.name, inputs).map { TimeText.time($0, now: now, calendar: calendar, locale: locale) } ?? noBackupYet
            var text = "\(set.title): \(lastBackup)"
            if someoneRuns, runs.contains(where: { $0.set == set.name && $0.phase == .waiting }) {
                text += " · waiting"
            }
            setLines.append(SetLine(id: set.name, title: set.title, lastBackup: lastBackup, text: text))
        }

        let settingsRight: Bool = { if case .ok = inputs.settings { return true } else { return false } }()
        let paused = inputs.pause?.isOn(now) ?? false
        // While a helper is finishing, launchd would start no new run of its set, and a click would do nothing.
        let action: Action? = !runs.isEmpty ? .cancel
            : paused ? nil
            : .backUpNow(enabled: settingsRight && inputs.finishing.isEmpty && inputs.jobs.contains { $0.loaded })

        // A button that would start nothing isn't offered.
        let startable = action == .backUpNow(enabled: true) ? Actions.startable(inputs) : []
        func alert(_ title: String, _ text: String, _ step: Step, for set: String) -> Alert {
            Alert(title: title, text: text, step: step == .backUpNow && !startable.contains(set) ? nil : step)
        }
        func overdueAlert(_ set: Settings.BackupSet, _ late: LateBackup) -> Alert {
            alert(ProblemText.overdueAlertTitle(set.title), ProblemText.overdueReason(late, now: now, calendar: calendar, locale: locale), .backUpNow, for: set.name)
        }

        var problems: [Problem] = []
        if case .wrong = inputs.settings {
            problems.append(Problem(id: "settings", kind: .settings, text: settingsText, click: .settings(.lastPane)))
        } else {
            let switchedOff = Set(inputs.jobs.filter { $0.background == .requiresApproval }.map { $0.set })
            if !switchedOff.isEmpty {
                problems.append(Problem(id: "switched-off", kind: .switchedOff, text: switchedOffText, click: .alert(Alert(
                    title: switchedOffText + ".", text: "To run backups, turn on every ResticBar and resticbar-helper item.",
                    step: .systemSettings(.backgroundActivity))), sets: sets.map { $0.name }.filter(switchedOff.contains)))
            }
            for job in inputs.jobs where !switchedOff.contains(job.set) && !(job.loaded && job.fileExists) {
                problems.append(Problem(id: "not-scheduled-\(job.set)", kind: .notScheduled, text: "\(title(job.set)): not scheduled", click: .settings(.backup(job.set)),
                                        sets: [job.set]))
            }
            for job in inputs.jobs where !switchedOff.contains(job.set) && job.loaded && job.fileExists && inputs.behind.contains(job.set) {
                problems.append(Problem(id: "schedule-\(job.set)", kind: .scheduleNotLoaded, text: "\(title(job.set)): new schedule not applied",
                                        click: .settings(.backup(job.set)), sets: [job.set]))
            }
            for set in sets {
                guard let result = inputs.alerts.sets[set.name]?.result, result.outcome != .badSettings else { continue }
                problems.append(Problem(id: "failure-\(set.name)", kind: .failure, text: "\(set.title): \(ProblemText.line(for: result))",
                                        click: result.outcome == .unreadable ? .files(set: set.name)
                                            : .alert(alert(ProblemText.alertTitle(set.title), ProblemText.reason(for: result), step(for: result, of: set.name), for: set.name)),
                                        sets: [set.name]))
            }
            for set in sets {
                guard let late = inputs.late.first(where: { $0.set == set.name }), late.overdue else { continue }
                problems.append(Problem(id: "overdue-\(set.name)", kind: .overdue, text: "\(set.title): \(ProblemText.overdueLine)",
                                        click: .alert(overdueAlert(set, late)), sets: [set.name]))
            }
            if case .ok(let settings) = inputs.settings, settings.pauseScript != nil, let failed = inputs.pauseScript, failed.stands(pause: inputs.pause, now: now) {
                problems.append(Problem(id: pauseScriptID, kind: .pauseScript, text: pauseScriptText,
                                        click: .alert(Alert(title: "The pause script failed.", text: failed.failed ?? PauseScriptState.interruptedText, step: .settings(.general)))))
            }
        }

        let failedPings = inputs.pings.compactMapValues { $0.failed.map { "Last ping failed: \($0)" } }

        // It isn't said during a pause, and not of a set that is being backed up.
        var late: [String: Alert] = [:]
        for set in sets where !paused && !runs.contains(where: { $0.set == set.name }) {
            late[set.name] = inputs.late.first { $0.set == set.name }.map { overdueAlert(set, $0) }
        }

        // The sets are the settings' own, so with wrong settings there is none.
        var applesOwnLines: [FilesLine] = []
        for set in sets {
            guard let result = inputs.lastResults[set.name], result.applesOwn.count > 0 else { continue }
            applesOwnLines.append(FilesLine(set: set.name, text: ProblemText.applesOwnCount(result.applesOwn.count), title: ProblemText.applesOwnLine(count: result.applesOwn.count),
                                            files: result.applesOwn))
        }

        // A set that no clock starts: said plainly, and never a problem. "<Title> isn't scheduled" is the problem
        // line for a set that launchd has no job for.
        var notes = sets.filter { $0.schedule.isEmpty }.map { "\($0.title): backs up manually" } + inputs.notes
        if case .ok(let settings) = inputs.settings, settings.pushover, phoneIsStuck(inputs.alerts, now: now) {
            notes.append(phoneNote)
        }

        let icon: Icon = !runs.isEmpty ? .backingUp : paused ? .paused : (problems.isEmpty ? .idle : .problem)
        var pauseRow = PauseRow.none
        if paused {
            pauseRow = .end
        } else if case .ok(let settings) = inputs.settings {
            pauseRow = .offer(settings.pauseChoicesDays)
        }
        return MenuState(icon: icon, headline: headline, setLines: setLines, problems: problems, failedPings: failedPings,
                         applesOwnLines: applesOwnLines, notes: notes, action: action, pauseRow: pauseRow,
                         isBusy: !runs.isEmpty || !inputs.finishing.isEmpty,
                         restoreLine: restoreLine(inputs), late: late)
    }

    /// When the set's latest backup was: the time of the one that the repository lists, or of a good one since that it hasn't been asked about.
    static func latestBackup(of set: String, _ inputs: StatusInputs) -> Date? {
        if let lastOk = inputs.lastResults[set]?.lastOk, inputs.repository?.askFailed != nil, lastOk > (inputs.repository?.asked ?? .distantPast) { return lastOk }
        return inputs.repository?.sets[set]?.time
    }

    /// What can be done about a failure. A run that only has to be tried again is "Back Up Now".
    private static func step(for result: LastResult, of set: String) -> Step {
        switch result.outcome {
        case .wrongPassword, .noRepository: return .settings(.general)
        case .keychainRefused:
            switch result.keychain?.why {
            case .locked, .noAnswer: return .backUpNow
            // A record from before 0.7.1 doesn't say which way it was. Mostly it is the password that has to be entered again.
            case .missing, .refused, nil: return .settings(.general)
            }
        case .noFiles: return .settings(.backup(set))
        case .noFullDiskAccess: return .systemSettings(.fullDiskAccess)
        case .locked, .failed, .unreadable, .badSettings, .ok, .cancelled, .interrupted: return .backUpNow
        }
    }

    /// Whether a message for the phone waits for more than the next start of a backup: Pushover refused one less than a day ago, as
    /// with a wrong key, or none has got through for a day.
    static func phoneIsStuck(_ alerts: AlertsState, now: Date) -> Bool {
        guard let oldest = alerts.unsent.map({ $0.time }).min() else { return false }
        if let refused = alerts.refused, PhoneMessages.holdsBack(refused, now: now) { return true }
        return now.timeIntervalSince(min(alerts.notSentSince ?? oldest, oldest)) >= phonePatience
    }

    /// One line at most: a restore that runs comes before a record of one that didn't finish, which the helper keeps while
    /// it runs too, and that before the last one's end.
    static func restoreLine(_ inputs: StatusInputs) -> RestoreLine? {
        if let running = inputs.restore.running { return .running(running, cancelAsksFirst: inputs.restore.cancelAsksFirst) }
        if inputs.unfinishedRestore != nil { return .unfinished }
        if inputs.unreadableRestoreRecord != nil { return .unreadableRecord }
        return inputs.restore.last.map { .last($0) }
    }

    // MARK: - a click on a notification

    /// The problem that the notification about the pause script leads to.
    public static let pauseScriptID = "pause-script"

    /// What a click on a notification about a set opens, as things are now: wrong settings, else the set's failure, else its other
    /// problems. `overdue`: it said that the set is overdue. The set can be that still though the menu doesn't say it, as just after
    /// the app was opened by that very click. With none of these it is over, and the newest backup shows that.
    public func click(set: String, overdue: Bool) -> Click {
        if let settings = problems.first(where: { $0.kind == .settings }) { return settings.click }
        let own = problems.filter { $0.sets.contains(set) }
        if let problem = own.first(where: { $0.kind == .failure }) ?? own.first { return problem.click }
        if overdue, let late = late[set] { return .alert(late) }
        return .backups
    }

    /// The same for a notification that is about no set, by its problem's identifier.
    public func click(problem id: String) -> Click {
        (problems.first { $0.kind == .settings } ?? problems.first { $0.id == id })?.click ?? .backups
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
        parts += notes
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
