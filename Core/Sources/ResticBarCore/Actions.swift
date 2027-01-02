import Foundation

/// A click that did nothing, as a plain line of the menu. It is over by itself once what was asked for has happened.
public enum ActionNote: Equatable {
    /// launchd didn't take the start of these sets, by name.
    case notTaken(sets: [String], since: Date)
    /// It took them, and they showed no sign of having started.
    case silent(sets: [String], since: Date)
    case pauseNotStarted
    case pauseNotEnded

    public static let pauseNotStartedText = "The pause couldn't be started"
    public static let pauseNotEndedText = "The pause couldn't be ended"
    public static func notTakenText(_ titles: [String]) -> String { titles.joined(separator: " and ") + " couldn't be started" }
    public static func silentText(_ titles: [String]) -> String { titles.joined(separator: " and ") + " didn't start. Click \"Back Up Now\" again." }

    /// The line as things are now, with the sets that haven't started since. nil once it is over.
    public func text(_ inputs: StatusInputs, now: Date) -> String? {
        switch self {
        case .notTaken(let sets, let since):
            let titles = Actions.silent(started: sets, since: since, inputs: inputs)
            return titles.isEmpty ? nil : ActionNote.notTakenText(titles)
        case .silent(let sets, let since):
            let titles = Actions.silent(started: sets, since: since, inputs: inputs)
            return titles.isEmpty ? nil : ActionNote.silentText(titles)
        case .pauseNotStarted: return inputs.pause?.isOn(now) == true ? nil : ActionNote.pauseNotStartedText
        case .pauseNotEnded: return inputs.pause?.isOn(now) == true ? ActionNote.pauseNotEndedText : nil
        }
    }

    /// Whether it can be forgotten. With wrong settings there are no sets to look at, and nothing has started for that.
    public func isOver(_ inputs: StatusInputs, now: Date) -> Bool {
        switch self {
        case .notTaken, .silent:
            guard case .ok = inputs.settings else { return false }
            return text(inputs, now: now) == nil
        case .pauseNotStarted, .pauseNotEnded: return text(inputs, now: now) == nil
        }
    }
}

/// What the menu's two buttons do. launchd is the only thing that starts a backup.
public enum Actions {
    /// Starts every set whose job is loaded, in the settings' order. They queue: one backup runs at a time.
    /// "Back Up Now" and the end of a pause both do this. A set that a helper is working on already isn't
    /// asked for. Returns the titles of the sets it couldn't start.
    public static func startAll(_ inputs: StatusInputs, launchctl: Launchctl) -> [String] {
        var notStarted: [String] = []
        for set in inputs.sets where !isBusy(set.name, inputs) {
            let loaded = inputs.jobs.first { $0.set == set.name }?.loaded ?? false
            if !loaded || !launchctl.kickstart(label: Locations.label(forSet: set.name)) {
                notStarted.append(set.title)
            }
        }
        return notStarted
    }

    /// Of the sets that were just started, the titles of those that show no sign of it a few seconds later:
    /// no run, no helper alive, and no result since. launchd can accept a start and then fail to launch the
    /// helper, as it does once after the app was replaced while its jobs were loaded; the helper then never
    /// runs, so nothing else would say that the click did nothing.
    public static func silent(started: [String], since: Date, inputs: StatusInputs) -> [String] {
        inputs.sets.filter { set in
            started.contains(set.name)
                && !inputs.liveRuns.contains { $0.set == set.name }
                && !inputs.finishing.contains(set.name)
                && (inputs.lastResults[set.name]?.ended ?? .distantPast) < since
        }.map { $0.title }
    }

    /// The sets that `startAll` asks launchd to start: those whose job is loaded and that no helper is working on.
    public static func startable(_ inputs: StatusInputs) -> [String] {
        inputs.sets.map { $0.name }.filter { name in
            !isBusy(name, inputs) && (inputs.jobs.first { $0.set == name }?.loaded ?? false)
        }
    }

    /// Of the sets that `startAll` asked for, those that launchd took, by name. `notStarted` is what `startAll` returned.
    public static func started(_ inputs: StatusInputs, notStarted: [String]) -> [String] {
        let titles = Dictionary(inputs.sets.map { ($0.name, $0.title) }, uniquingKeysWith: { first, _ in first })
        return startable(inputs).filter { !notStarted.contains(titles[$0] ?? $0) }
    }

    /// A helper is working on the set: it has a live run, or it is alive without one.
    private static func isBusy(_ name: String, _ inputs: StatusInputs) -> Bool {
        inputs.liveRuns.contains { $0.set == name } || inputs.finishing.contains(name)
    }

    /// Stops every run that a helper is working on, the waiting ones included.
    /// The helper turns SIGINT into a cancel: restic stores no backup and leaves no lock. SIGTERM is what macOS sends at a
    /// restart, and the helper takes that for a run that was cut off.
    public static func cancel(_ inputs: StatusInputs, launchctl: Launchctl) {
        for run in inputs.liveRuns {
            _ = launchctl.kill(label: Locations.label(forSet: run.set), signal: "SIGINT")
        }
    }
}
