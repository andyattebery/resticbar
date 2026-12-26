import Foundation

/// What the menu's two buttons do. launchd is the only thing that starts a backup.
public enum Actions {
    /// Starts every set whose job is loaded, in the settings' order. They queue: one backup runs at a time.
    /// Returns the titles of the sets it couldn't start.
    public static func backUpNow(_ inputs: StatusInputs, launchctl: Launchctl) -> [String] {
        var notStarted: [String] = []
        for set in inputs.sets {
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

    /// The sets that `backUpNow` asks launchd to start: those whose job is loaded.
    public static func startable(_ inputs: StatusInputs) -> [String] {
        inputs.sets.map { $0.name }.filter { name in inputs.jobs.first { $0.set == name }?.loaded ?? false }
    }

    /// Stops every run that a helper is working on, the waiting ones included.
    /// The helper turns SIGTERM into a cancel: restic stores no backup and leaves no lock.
    public static func cancel(_ inputs: StatusInputs, launchctl: Launchctl) {
        for run in inputs.liveRuns {
            _ = launchctl.kill(label: Locations.label(forSet: run.set), signal: "SIGTERM")
        }
    }
}
