import Foundation

/// A set whose next backup was due and hasn't come yet.
public struct LateBackup: Equatable {
    public var set: String
    /// When its last run ended, whatever its outcome. One that was cut off or found wrong settings didn't end a backup: then
    /// it is the last good one's end. nil when there is none.
    public var lastEnded: Date?
    /// How its last run ended. nil when it has never run.
    public var lastOutcome: Outcome?
    /// The first start of the set's schedule after that, and after the schedule was written.
    public var scheduled: Date
    /// Whether it has been late for long enough to be said.
    public var overdue: Bool
}

/// When a set's next backup is due, by its schedule. launchd reads the same schedule: a field that is missing means
/// every, and with both a day and a weekday either one counts.
public enum Overdue {
    /// How long the Mac is awake after a due time before the backup counts as overdue.
    public static let patience: TimeInterval = 90 * 60

    /// The first start of the schedule after a run ended, and when the next backup is due. Due is the later of that
    /// start and the end plus the schedule's longest gap: launchd may keep the old time zone after a flight, and may
    /// drop a start that falls into a running job. nil for a schedule without a start.
    ///
    /// `moved`: the Mac's time zone has changed since. By the new one the same start can come hours after that, so a backup is
    /// only due at the first start by the new zone once the gap is about over.
    static func due(schedule: [Settings.ScheduleEntry], after ended: Date, timeZone: TimeZone, moved: Bool = false) -> (scheduled: Date, due: Date)? {
        guard let gap = longestGap(schedule), let first = firstStart(after: ended, schedule: schedule, timeZone: timeZone) else { return nil }
        let due = max(first, ended.addingTimeInterval(gap))
        // An hour before the gap is over: a backup can have taken that long after its start.
        let nearly = ended.addingTimeInterval(gap - min(3600, gap / 2))
        guard moved, let start = firstStart(after: nearly, schedule: schedule, timeZone: timeZone) else { return (first, due) }
        return (first, max(due, start))
    }

    /// The first minute after `time` that the schedule names, in the zone given.
    static func firstStart(after time: Date, schedule: [Settings.ScheduleEntry], timeZone: TimeZone) -> Date? {
        guard longestGap(schedule) != nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var day = calendar.startOfDay(for: time)
        for _ in 0..<scannedDays {
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: day).map(calendar.startOfDay(for:)) else { return nil }
            let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
            let entries = schedule.filter { names($0, month: parts.month ?? 0, day: parts.day ?? 0, weekday: (parts.weekday ?? 1) - 1) }
            // Minute by minute, by the zone's own offset: a change of daylight-saving time falls into a day.
            var minute = day
            while !entries.isEmpty, minute < tomorrow {
                if minute > time {
                    let clock = (Int(minute.timeIntervalSince1970) + timeZone.secondsFromGMT(for: minute)) / 60 % minutesInADay
                    if entries.contains(where: { ($0.hour ?? clock / 60) == clock / 60 && ($0.minute ?? clock % 60) == clock % 60 }) { return minute }
                }
                minute.addTimeInterval(60)
            }
            day = tomorrow
        }
        return nil
    }

    /// The longest time between two starts of the schedule, counted in whole days of 24 hours. nil for a schedule
    /// with no start, or with a single one in nine years.
    static func longestGap(_ schedule: [Settings.ScheduleEntry]) -> TimeInterval? {
        var longest: Int?
        var before: Int?
        // Days with the same entries have the same starts.
        var known: [[Int]: (first: Int, last: Int, gap: Int)] = [:]
        // From 1 January 2023, a Sunday: nine years have two 29ths of February in them.
        var year = 2023, month = 1, day = 1
        for index in 0..<scannedDays {
            let entries = schedule.indices.filter { names(schedule[$0], month: month, day: day, weekday: index % 7) }
            if !entries.isEmpty {
                let starts = known[entries] ?? startsInADay(entries.map { schedule[$0] })
                known[entries] = starts
                let gaps = [before.map { index * minutesInADay + starts.first - $0 }, starts.gap > 0 ? starts.gap : nil].compactMap { $0 }
                if let gap = gaps.max() { longest = max(longest ?? 0, gap) }
                before = index * minutesInADay + starts.last
            }
            day += 1
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            if day > [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] {
                day = 1
                month += 1
                if month > 12 {
                    month = 1
                    year += 1
                }
            }
        }
        return longest.map { TimeInterval($0 * 60) }
    }

    private static let minutesInADay = 24 * 60
    private static let scannedDays = 9 * 366

    /// Whether an entry has a start on that day. `weekday` is 0 for Sunday; launchd takes 7 for Sunday too.
    private static func names(_ entry: Settings.ScheduleEntry, month: Int, day: Int, weekday: Int) -> Bool {
        if let wanted = entry.month, wanted != month { return false }
        switch (entry.day, entry.weekday.map { $0 % 7 }) {
        case (nil, nil): return true
        case (let wanted?, nil): return wanted == day
        case (nil, let wanted?): return wanted == weekday
        case (let wantedDay?, let wantedWeekday?): return wantedDay == day || wantedWeekday == weekday
        }
    }

    /// The first and the last start of a day with these entries, in minutes, and the longest gap between two of them.
    private static func startsInADay(_ entries: [Settings.ScheduleEntry]) -> (first: Int, last: Int, gap: Int) {
        let starts = (0..<minutesInADay).filter { minute in
            entries.contains { ($0.hour ?? minute / 60) == minute / 60 && ($0.minute ?? minute % 60) == minute % 60 }
        }
        return (starts.first ?? 0, starts.last ?? 0, zip(starts, starts.dropFirst()).map { $1 - $0 }.max() ?? 0)
    }
}

/// Which sets are late, and which of them are overdue. It remembers since when it has seen a due time pass, by the time
/// the Mac has been awake, so a night asleep doesn't count. The memory is gone when the menu bar item is quit: a warning
/// comes later then, never earlier.
public struct OverdueWatch {
    /// For each set that is late: how long the Mac had been awake when that was first seen.
    private var seen: [String: TimeInterval] = [:]
    /// The sets that were said to be overdue and are late since.
    private var said: Set<String> = []
    /// What was worked out for each set. It only changes with these three, and a look comes many times an hour.
    private var nexts: [String: Next] = [:]
    /// The Mac's time zone at the last look, and when it was last seen to change.
    private var zone: TimeZone?
    private var zoneChanged: Date?

    private struct Next {
        var from: Date
        var schedule: [Settings.ScheduleEntry]
        var timeZone: TimeZone
        var moved: Bool
        var result: (scheduled: Date, due: Date)?
    }

    public init() {}

    /// One look. `uptime` is a clock that stands still while the Mac sleeps. `late` has every set whose due time has
    /// passed, in the settings' order; `new` are those that are overdue since this look.
    public mutating func look(_ inputs: StatusInputs, now: Date, timeZone: TimeZone,
                              uptime: TimeInterval) -> (late: [LateBackup], new: [LateBackup]) {
        if let zone, zone != timeZone { zoneChanged = now }
        zone = timeZone
        var late: [LateBackup] = []
        var counted: [String: TimeInterval] = [:]
        for set in inputs.sets {
            guard var backup = lateBackup(of: set, inputs, now: now, timeZone: timeZone) else { continue }
            // Where a backup can't start, the menu says why in a line of its own, and the count begins anew after it.
            if inputs.pause?.isOn(now) != true, OverdueWatch.hasAJob(set.name, inputs) {
                let since = seen[set.name] ?? uptime
                counted[set.name] = since
                // While a run is live it isn't said. The count goes on: a run that is cut off is no end of a backup.
                backup.overdue = uptime - since >= Overdue.patience && !inputs.liveRuns.contains { $0.set == set.name }
            }
            late.append(backup)
        }
        seen = counted
        let new = late.filter { $0.overdue && !said.contains($0.set) }
        said = said.intersection(counted.keys).union(new.map { $0.set })
        return (late, new)
    }

    /// The set as a late one, if its due time has passed. It counts from its last run's end, and from the day its job
    /// was written when that is later: what came before a new or changed schedule was no start of it.
    private mutating func lateBackup(of set: Settings.BackupSet, _ inputs: StatusInputs, now: Date, timeZone: TimeZone) -> LateBackup? {
        let last = inputs.lastResults[set.name]
        // A run that was cut off, or that found wrong settings, is no end of a backup, and its record has a time all the same.
        let ran = last?.outcome != .interrupted && last?.outcome != .badSettings
        let ended = ran ? last?.ended : last?.lastOk
        let written = inputs.jobs.first { $0.set == set.name }?.written
        guard let from = [ended, written].compactMap({ $0 }).max(), let next = next(of: set, after: from, timeZone: timeZone),
              next.due <= now else { return nil }
        return LateBackup(set: set.name, lastEnded: ended, lastOutcome: last?.outcome, scheduled: next.scheduled, overdue: false)
    }

    private mutating func next(of set: Settings.BackupSet, after from: Date, timeZone: TimeZone) -> (scheduled: Date, due: Date)? {
        let moved = zoneChanged.map { from < $0 } ?? false
        if let have = nexts[set.name], have.from == from, have.schedule == set.schedule, have.timeZone == timeZone, have.moved == moved { return have.result }
        let result = Overdue.due(schedule: set.schedule, after: from, timeZone: timeZone, moved: moved)
        nexts[set.name] = Next(from: from, schedule: set.schedule, timeZone: timeZone, moved: moved, result: result)
        return result
    }

    /// Whether launchd has a job for the set that it may start.
    private static func hasAJob(_ set: String, _ inputs: StatusInputs) -> Bool {
        inputs.jobs.contains { $0.set == set && $0.loaded && $0.fileExists && $0.background != .requiresApproval }
    }
}
