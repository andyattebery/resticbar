import Foundation

/// The left side of the window with the backups: a section for each set, and in it the days that have backups, newest first.
/// It is made from the repository's list, the settings and the time alone.
public struct BackupSidebar: Equatable {
    public struct Backup: Equatable, Identifiable {
        public var id: String
        public var time: Date
        public var paths: [String]
        /// The section it is in.
        public var section: String
        /// The name of the settings' set whose paths it has, if there is one.
        public var set: String?
        public var files: Int?
        public var size: Int?
        public var added: Int?
        public var shortId: String
    }

    /// One backup of a day with several, by its time of day.
    public struct Hour: Equatable, Identifiable {
        public var backup: Backup
        public var label: String
        public var id: String { backup.id }
    }

    /// One row: a day. It stands for its newest backup. With several backups it opens to its hours.
    public struct Day: Equatable, Identifiable {
        public var id: String
        public var label: String
        public var newest: Backup
        /// Empty for a day with one backup.
        public var hours: [Hour]
    }

    public struct Section: Equatable, Identifiable {
        public var id: String
        public var title: String
        /// The set's name, or nil for backups whose paths no set has.
        public var set: String?
        public var days: [Day]

        public var backups: [Backup] { days.flatMap { $0.hours.isEmpty ? [$0.newest] : $0.hours.map { $0.backup } } }
    }

    /// Which backup the window shows, and what there is to say about how it was chosen.
    public struct Pick: Equatable {
        public var backup: Backup?
        public var note: String?
    }

    public var sections: [Section]

    public init(sections: [Section] = []) {
        self.sections = sections
    }

    public var isEmpty: Bool { sections.isEmpty }

    /// The sets' sections come first, in the settings' order, then one for each group of paths that no set has, by its paths.
    /// A set without a backup has no section.
    public static func make(snapshots: [SnapshotInfo], settings: Settings, now: Date, calendar: Calendar, locale: Locale) -> BackupSidebar {
        var groups: [String: [SnapshotInfo]] = [:]
        var others: [String: [String]] = [:]
        let sets = settings.sets.map { (set: $0, paths: Snapshots.normalised($0.paths)) }
        func sectionID(_ snapshot: SnapshotInfo) -> String {
            let paths = Snapshots.normalised(snapshot.paths)
            if let own = sets.first(where: { $0.paths == paths }) { return setSection(own.set.name) }
            let id = "paths:" + paths.joined(separator: "\n")
            others[id] = paths
            return id
        }
        for snapshot in snapshots { groups[sectionID(snapshot), default: []].append(snapshot) }

        var order: [(id: String, title: String, set: String?)] = settings.sets.map { (setSection($0.name), $0.title, $0.name) }
        order += others.map { (id: $0.key, title: $0.value.joined(separator: ", "), set: String?.none) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        let dayFormat = DateFormatter()
        dayFormat.calendar = calendar
        dayFormat.timeZone = calendar.timeZone
        dayFormat.locale = locale
        let today = calendar.startOfDay(for: now)
        func label(_ day: Date) -> String {
            switch calendar.dateComponents([.day], from: day, to: today).day {
            case 0: return "Today"
            case 1: return "Yesterday"
            default:
                // The year only where it isn't this one.
                let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
                dayFormat.setLocalizedDateFormatFromTemplate(sameYear ? "EEEMMMd" : "EEEMMMdy")
                return dayFormat.string(from: day)
            }
        }

        var sections: [Section] = []
        for (id, title, set) in order {
            guard let own = groups[id] else { continue }
            let backups = own.sorted { ($0.time, $0.id) > ($1.time, $1.id) }.map { snapshot in
                Backup(id: snapshot.id, time: snapshot.time, paths: snapshot.paths, section: id, set: set, files: snapshot.totalFilesProcessed,
                       size: snapshot.totalBytesProcessed, added: snapshot.dataAdded, shortId: snapshot.shortId ?? String(snapshot.id.prefix(8)))
            }
            var days: [Day] = []
            var start = 0
            while start < backups.count {
                let day = calendar.startOfDay(for: backups[start].time)
                var end = start + 1
                while end < backups.count, calendar.startOfDay(for: backups[end].time) == day { end += 1 }
                let ofDay = Array(backups[start..<end])
                let hours = ofDay.count == 1 ? [] : ofDay.map { Hour(backup: $0, label: TimeText.clock($0.time, calendar: calendar, locale: locale)) }
                days.append(Day(id: "day:\(id):\(Int(day.timeIntervalSince1970))", label: label(day), newest: ofDay[0], hours: hours))
                start = end
            }
            sections.append(Section(id: id, title: title, set: set, days: days))
        }
        return BackupSidebar(sections: sections)
    }

    public static func setSection(_ name: String) -> String { "set:" + name }

    /// A section with some of its backups alone, as those with results of a search. A day with one of them left stands for that one.
    /// The section is there also without any.
    public func only(_ ids: Set<String>, in section: String) -> BackupSidebar {
        BackupSidebar(sections: sections.filter { $0.id == section }.map { whole in
            var section = whole
            section.days = whole.days.compactMap { day in
                guard !day.hours.isEmpty else { return ids.contains(day.newest.id) ? day : nil }
                let left = day.hours.filter { ids.contains($0.id) }
                return left.first.map { Day(id: day.id, label: day.label, newest: $0.backup, hours: left.count == 1 ? [] : left) }
            }
            return section
        })
    }

    // MARK: - finding

    public var backups: [Backup] { sections.flatMap { $0.backups } }

    public func backup(_ id: String) -> Backup? { backups.first { $0.id == id } }

    /// The backup that a row stands for: a day's row is its newest, an hour's row its own.
    public func backup(ofRow row: String) -> Backup? {
        for section in sections {
            for day in section.days {
                if day.id == row { return day.newest }
                if let hour = day.hours.first(where: { $0.id == row }) { return hour.backup }
            }
        }
        return nil
    }

    /// The row that shows a backup as picked: its day's row when it is the day's newest, else its hour's.
    /// The row that stands for a backup while every day is closed.
    public func row(of backup: String) -> String? { row(of: backup, openDays: []) }

    /// The row that shows as picked. A day that is open shows each of its backups as an hour, its newest too, so the hour's
    /// row is the one. A day that is closed stands for its newest backup alone: with an older one of its hours picked, no
    /// row shows as picked, and a click on the day gets its newest.
    public func row(of backup: String, openDays: Set<String>) -> String? {
        day(of: backup).map { day in
            if day.hours.isEmpty { return day.id }
            if openDays.contains(day.id) { return backup }
            return day.newest.id == backup ? day.id : backup
        }
    }

    /// The day a backup is in, which has to be open for an hour's row to show.
    public func day(of backup: String) -> Day? {
        sections.flatMap { $0.days }.first { $0.newest.id == backup || $0.hours.contains { $0.id == backup } }
    }

    /// Of a section's backups, the one nearest in time. Of two that are as near, the newer.
    public func nearest(inSection section: String, to time: Date) -> Backup? {
        sections.first { $0.id == section }?.backups.min {
            (abs($0.time.timeIntervalSince(time)), $1.time) < (abs($1.time.timeIntervalSince(time)), $0.time)
        }
    }

    // MARK: - which backup is picked

    /// When the window opens for the first time: the newest backup of the first set that has one.
    public var first: Pick { Pick(backup: sections.first?.days.first?.newest) }

    /// When the window opens again: the newest backup of the section that was shown last.
    public func again(lastSection: String?) -> Pick {
        Pick(backup: sections.first { $0.id == lastSection }?.days.first?.newest ?? first.backup)
    }

    /// After the list was read again. A backup that is still there stays picked, whatever is new. One that is gone, as after
    /// a cleanup, gives way to the nearest in time of its section, and a line says so.
    public func after(picked: Backup?, calendar: Calendar, locale: Locale) -> Pick {
        guard let picked else { return first }
        if let still = backup(picked.id) { return Pick(backup: still) }
        let gone = "The backup of \(TimeText.full(picked.time, calendar: calendar, locale: locale)) is no longer in the repository."
        if let near = nearest(inSection: picked.section, to: picked.time) {
            return Pick(backup: near, note: gone + " This is the one nearest in time.")
        }
        return Pick(backup: first.backup, note: gone)
    }

    // MARK: - what is said about the picked backup

    /// Beneath the window's title: `Home, Dec 26, 2026 at 2:00 PM`.
    public func subtitle(_ backup: Backup, calendar: Calendar, locale: Locale) -> String {
        let title = sections.first { $0.id == backup.section }?.title ?? backup.paths.joined(separator: ", ")
        return "\(title), \(TimeText.full(backup.time, calendar: calendar, locale: locale))"
    }

    public struct Fact: Equatable, Identifiable {
        public var label: String
        public var value: String
        public var id: String { label }
    }

    public static let idLabel = "ID"

    /// What the backup stored, as labelled values: Files, Size, Added, ID. One that restic didn't note is left out.
    public static func facts(_ backup: Backup, locale: Locale) -> [Fact] {
        let number = NumberFormatter()
        number.numberStyle = .decimal
        number.locale = locale
        var facts: [Fact] = []
        if let files = backup.files { facts.append(Fact(label: "Files", value: number.string(from: NSNumber(value: files)) ?? String(files))) }
        if let size = backup.size { facts.append(Fact(label: "Size", value: TimeText.size(size))) }
        if let added = backup.added { facts.append(Fact(label: "Added", value: TimeText.size(added))) }
        facts.append(Fact(label: idLabel, value: backup.shortId))
        return facts
    }
}
