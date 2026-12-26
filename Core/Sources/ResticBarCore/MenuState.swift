import Foundation

/// What the menu bar item shows. It is made from `StatusInputs` alone: no files, no clock of its own.
public struct MenuState: Equatable {
    public enum Icon: String, Equatable {
        case idle
        case backingUp = "backing up"
        case problem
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

    public var icon: Icon
    /// The first line, while a backup runs or waits.
    public var headline: String?
    public var setLines: [SetLine]
    public var problems: [Problem]
    public var notes: [String]
    public var action: Action

    /// What the menu bar item shows before it has read anything.
    public static let starting = MenuState(icon: .idle, headline: nil, setLines: [], problems: [], notes: [],
                                           action: .backUpNow(enabled: false))

    public static let settingsText = "The settings file is wrong"
    public static let switchedOffText = "ResticBar's background activity is switched off in System Settings"

    public static func make(_ inputs: StatusInputs, now: Date, calendar: Calendar) -> MenuState {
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
                text += TimeText.time(lastOk, now: now, calendar: calendar) + " (this Mac's record)"
            } else if let listed {
                text += TimeText.time(listed, now: now, calendar: calendar)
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
        }

        let icon: Icon = !runs.isEmpty ? .backingUp : (problems.isEmpty ? .idle : .problem)
        let settingsRight: Bool = { if case .ok = inputs.settings { return true } else { return false } }()
        // While a helper is finishing, launchd would start no new run of its set, and a click would do nothing.
        let action: Action = !runs.isEmpty ? .cancel
            : .backUpNow(enabled: settingsRight && inputs.finishing.isEmpty && inputs.jobs.contains { $0.loaded })
        return MenuState(icon: icon, headline: headline, setLines: setLines, problems: problems, notes: inputs.notes, action: action)
    }

    /// The menu's words on one line, for the log. The first line with its percentage isn't in it,
    /// so a running backup doesn't change it every second.
    public var logLine: String {
        let actionText: String
        switch action {
        case .cancel: actionText = "Cancel Backup"
        case .backUpNow(let enabled): actionText = enabled ? "Back Up Now" : "Back Up Now (can't be clicked)"
        }
        let parts = [icon.rawValue] + setLines.map { $0.text } + problems.map { "! " + $0.text } + notes + [actionText]
        return "menu: " + parts.joined(separator: " | ")
    }
}

extension MenuState.Detail {
    init(title: String, text: String, unreadable: [LastResult.UnreadableItem], more: Int) {
        self.init(title: title, since: nil, lastTried: nil, text: text, unreadable: unreadable, more: more)
    }
}
