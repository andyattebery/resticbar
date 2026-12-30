import Foundation

/// What a restore's report lists: a row for each file, kept by how it ended.
public struct RestoreReport: Equatable {
    public enum Kind: String, Equatable, CaseIterable {
        case failed, unfinished, leftAlone, keptAside, leftover, replaced, restored
    }

    public struct Row: Equatable, Identifiable {
        public var id: Int
        public var name: String
        /// The folder it came from: its own folder in the backup, with `~` for the home folder. Where it is restored to
        /// stands once above the table, as `To`. For what was kept aside or left over, the folder it is in on the Mac.
        public var folder: String
        /// Its status, as `RestoreReport.status` writes it: how the file ended, and what more is known. Empty only for
        /// what was selected and not looked at yet.
        public var reason: String
        /// What "Copy" takes: the whole path of the restored file.
        public var path: String
        /// A file's size in the backup. nil for a link, a folder, and what the helper gives no size for.
        public var size: Int?
        public var sizeText: String { size.map(TimeText.size) ?? FolderTexts.noSize }
    }

    /// The table's columns.
    public enum Column: String, Equatable, CaseIterable {
        case name, folder, size, status

        public var title: String {
            switch self {
            case .name: return "Name"
            case .folder: return "Folder"
            case .size: return "Size"
            case .status: return "Status"
            }
        }
    }

    public struct Sort: Equatable {
        public var column: Column
        public var ascending: Bool

        /// As the table starts: by status, which has the failures first.
        public init(column: Column = .status, ascending: Bool = true) {
            self.column = column
            self.ascending = ascending
        }
    }

    /// The rows in the table's order. Names and folders as Finder sorts them. By status, the kinds stand in the order of
    /// `statusOrder`, what needs a look first and the restored last, and within a kind by the text. Where two are alike
    /// in the column, the name decides, and then the folder. What has no value in the column, as a link has no size and
    /// a selected item no status, is at the end both ways, by name.
    public static func sorted(_ rows: [Row], by sort: Sort) -> [Row] {
        func byName(_ one: Row, _ other: Row) -> Bool {
            let order = one.name.localizedStandardCompare(other.name)
            if order != .orderedSame { return order == .orderedAscending }
            let folders = one.folder.localizedStandardCompare(other.folder)
            return folders == .orderedSame ? one.id < other.id : folders == .orderedAscending
        }
        func hasValue(_ row: Row) -> Bool {
            switch sort.column {
            case .name: return true
            case .folder: return !row.folder.isEmpty
            case .size: return row.size != nil
            case .status: return !row.reason.isEmpty
            }
        }
        func compare(_ one: Row, _ other: Row) -> ComparisonResult {
            switch sort.column {
            case .name: return .orderedSame
            case .folder: return one.folder.localizedStandardCompare(other.folder)
            case .size: return (one.size ?? 0) < (other.size ?? 0) ? .orderedAscending : (one.size ?? 0) > (other.size ?? 0) ? .orderedDescending : .orderedSame
            case .status:
                let ranks = (RestoreReport.rank(one.reason), RestoreReport.rank(other.reason))
                if ranks.0 != ranks.1 { return ranks.0 < ranks.1 ? .orderedAscending : .orderedDescending }
                return one.reason.localizedStandardCompare(other.reason)
            }
        }
        return rows.sorted { one, other in
            if hasValue(one) != hasValue(other) { return hasValue(one) }
            if !hasValue(one) { return byName(one, other) }
            switch compare(one, other) {
            case .orderedSame: return sort.column == .name && !sort.ascending ? byName(other, one) : byName(one, other)
            case .orderedAscending: return sort.ascending
            case .orderedDescending: return !sort.ascending
            }
        }
    }

    public struct Group: Equatable {
        public var kind: Kind
        /// How many there are, which can be more than the rows that are kept.
        public var count: Int
        public var rows: [Row]
        /// `and 213,000 more`, for the rows that aren't kept.
        public var more: Int { max(0, count - rows.count) }
    }

    /// Of what was restored, the rows that are kept: a restore of a home folder has hundreds of thousands.
    public static let mostRestoredRows = 1000

    /// In the order failed, unfinished, skipped, kept aside, left over, replaced, restored. One with nothing in it is left out.
    public var groups: [Group]

    /// Every row, for the one table that the page has: how each file ended is its status, so the table needs no headings.
    public var rows: [Row] { groups.flatMap { $0.rows } }

    /// The table's last line when there are more files than rows: `and 213,000 more`.
    public var moreText: String? {
        let more = groups.reduce(0) { $0 + $1.more }
        return more > 0 ? "and \(more.formatted()) more" : nil
    }

    /// The first part of every status, in the order in which the counts and a sort by status have them: what needs a
    /// look first, and the restored last.
    static let statusOrder = ["Failed", "Not restored", "Incomplete", "Not verified", "Skipped", "Kept aside", "Left over", "Replaced", "Restored"]

    /// How a status counts: its first part, but a file that is there and wasn't compared with the backup is `Not verified`,
    /// not restored.
    static func counted(_ status: String) -> String {
        if status == RestoreReport.status(.unfinished, why: "unchecked") { return "Not verified" }
        return status.split(separator: ":", maxSplits: 1).first.map(String.init) ?? status
    }

    static func rank(_ status: String) -> Int {
        statusOrder.firstIndex(of: status.split(separator: ":", maxSplits: 1).first.map(String.init) ?? status) ?? statusOrder.count
    }

    /// How many files ended in which way, for a value above the table: `6 not restored, 6 restored`, in the order of
    /// `statusOrder`. Of the restored it counts all, also those that have no row. nil without a file.
    public var countsText: String? {
        let how = RestoreReport.counted
        var counts: [String: Int] = [:]
        for group in groups {
            let plain = how(RestoreReport.status(group.kind, why: nil))
            if group.kind == .failed || group.kind == .unfinished {
                // Each of these says for itself how it ended: after a stop some are restored but for their dates.
                for row in group.rows { counts[how(row.reason), default: 0] += 1 }
                counts[plain, default: 0] += group.more
            } else {
                counts[plain, default: 0] += group.count
            }
        }
        let parts = RestoreReport.statusOrder.compactMap { name in counts[name].flatMap { $0 > 0 ? "\($0.formatted()) \(name.lowercased())" : nil } }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// A row's status: how the file ended, and after a colon what more is known of it. One form for every row, so that a
    /// sort by this column keeps each kind together: `Restored`, `Restored: attributes not set`,
    /// `Failed: no space left on device`, `Skipped: unsupported file type`.
    public static func status(_ kind: Kind, why: String?) -> String {
        func with(_ how: String, _ detail: String?) -> String { (detail ?? "").isEmpty ? how : "\(how): \(detail ?? "")" }
        switch kind {
        case .restored: return "Restored"
        case .replaced: return "Replaced"
        case .leftAlone: return with("Skipped", RestoreOffer.words(why: why))
        case .keptAside: return with("Kept aside", why)
        case .leftover: return with("Left over", why)
        case .failed, .unfinished:
            // What is known of a file after a restic that didn't reach its end, or by a look at the folder later.
            switch why {
            case "written": return "Restored: attributes not set"
            case "unchecked", "wholeSize", "there": return "Restored: not verified"
            case "partlyThere": return "Incomplete"
            case "notWritten", "notThere": return "Not restored"
            case "notReached": return "Not verified"
            default: return with(kind == .failed ? "Failed" : "Not restored", why)
            }
        }
    }

    /// Whether the report opens by itself: anything is there but what went well.
    public var opensByItself: Bool { groups.contains { $0.kind != .restored && $0.kind != .replaced } }
}

/// A restore that the window started, from the lines of `restore write`: what the sidebar's panel, the restore's page and the menu say, the bar, the
/// questions before a stop, and at its end the report.
public struct RestoreActivity: Equatable {
    public struct Question: Equatable {
        public var title: String
        public var text: String
        /// The button that goes on with the restore.
        public var keep: String
        /// The button that stops it.
        public var stop: String
    }

    /// How long `Starting the restore` stands for a restic that hasn't printed anything.
    public static let patience: TimeInterval = 10

    /// What is restored: `notes`, or `3 items`.
    public let name: String
    public let place: String
    private let home: String
    /// It runs again over the folder of a restore that didn't finish.
    public let isFinish: Bool

    public private(set) var phase: HelperLine.Phase?
    /// Since when restic is waited for.
    private var waitingSince: Date?
    private var files = 0, totalFiles = 0, bytes = 0, totalBytes = 0
    private var hasProgress = false
    public private(set) var isRunning = true
    /// A restore that couldn't start, or that ended without saying how: what, and why.
    public private(set) var alert: HelperAnswer.Problem?
    public private(set) var wasStopped = false

    private var rows: [RestoreReport.Kind: [RestoreReport.Row]] = [:]
    private var counts: [RestoreReport.Kind: Int] = [:]
    /// restic's or the helper's last words at a bad end that named files, and the plain reason of a restore that couldn't start.
    private var failedWords: String?
    private var startReason: String?
    /// What a finish said at its end, when the restore before it stays what the page shows.
    private var finishError: String?
    private var end: HelperLine?
    private var nextRow = 0

    public init(name: String, place: String, home: String, isFinish: Bool = false) {
        self.name = name
        self.place = place
        self.home = home
        self.isFinish = isFinish
    }

    // MARK: - the helper's lines

    public mutating func take(_ line: HelperLine, now: Date) {
        switch line.type {
        case .phase:
            guard let next = line.phase else { return }
            if next == .waiting, phase != .waiting { waitingSince = now }
            phase = next
        case .progress:
            hasProgress = true
            totalFiles = max(0, line.totalFiles ?? totalFiles)
            totalBytes = max(0, line.totalBytes ?? totalBytes)
            // Never above the total, whatever is reported: a count that passes it reads as broken.
            files = min(max(0, line.files ?? files), totalFiles)
            bytes = min(max(0, line.bytes ?? bytes), totalBytes)
        case .result:
            guard let path = line.path, let kind = line.result.flatMap({ RestoreReport.Kind(rawValue: $0.rawValue) }) else { return }
            add(kind, path, reason: RestoreReport.status(kind, why: line.why), source: line.source, size: line.size)
        case .keptAside:
            if let path = line.path { add(.keptAside, path, reason: RestoreReport.status(.keptAside, why: "now at " + tilde(line.now ?? ""))) }
        case .leftover:
            if let path = line.path { add(.leftover, path, reason: RestoreReport.status(.leftover, why: "a folder of an earlier restore that couldn't be cleared up")) }
        case .end:
            end = line
        default: break
        }
    }

    /// `source` is where the helper says the file is in the backup. Without it the folder is the one the path is in.
    private mutating func add(_ kind: RestoreReport.Kind, _ path: String, reason: String, source: String? = nil, size: Int? = nil) {
        counts[kind, default: 0] += 1
        guard kind != .restored || (rows[kind]?.count ?? 0) < RestoreReport.mostRestoredRows else { return }
        rows[kind, default: []].append(RestoreReport.Row(id: nextRow, name: PathText.name(path), folder: tilde(PathText.parent(source ?? path)), reason: reason,
                                                         path: path, size: size))
        nextRow += 1
    }

    /// What the page has as `Error`: restic's own words, or the plain reason where there are none. nil without either.
    public var errorWords: String? {
        [finishError, alert?.words, startReason, failedWords].compactMap { $0 }.first { !$0.isEmpty }
    }

    /// A finish that ended without a word on anything, and before restic began to write, as one that was refused or
    /// stopped at its start, changed nothing that the restore before it reported. So that one stays what the page shows,
    /// with what the finish said as its error: its report still describes the folder. `earlier` is the restore that this
    /// start of the app ran into the same folder.
    public func keeping(_ earlier: RestoreActivity?) -> RestoreActivity {
        guard isFinish, !isRunning, end == nil, report == nil, !hadBegun, var earlier, !earlier.isRunning, earlier.place == place,
              earlier.report != nil else { return self }
        earlier.finishError = errorWords
        return earlier
    }

    /// The helper has ended.
    public mutating func ended(_ answer: HelperAnswer) {
        isRunning = false
        wasStopped = answer == .stopped
        guard answer != .stopped else { return }
        if case .failed(let words) = answer, end != nil { failedWords = words }
        if let end {
            // The helper said how each file went, and then ended badly all the same: with a failed file that is its way of
            // saying so. Without one, restic reported an error that names no file, and the restore doesn't count as finished.
            if case .failed(let words) = answer, (end.failed ?? 0) == 0, (end.unfinished ?? 0) == 0 {
                alert = HelperAnswer.Problem(title: "An error was reported during the restore of “\(name)”, so it doesn't count as finished.", words: words, canTryAgain: false)
            }
            // The repository never let the restore begin, and the helper named the files all the same, as it does when
            // something was put into the waiting folder: the files' count alone wouldn't say why.
            if [.locked, .noRepository, .wrongPassword].contains(answer), let problem = answer.problem {
                alert = HelperAnswer.Problem(title: "The restore of “\(name)” didn't start. " + problem.title, words: problem.words, canTryAgain: problem.canTryAgain)
                startReason = problem.title
            }
            return
        }
        switch answer {
        case .refused(let why): alert = HelperAnswer.Problem(title: "“\(name)” can't be restored.", words: why, canTryAgain: false)
        case .done: alert = HelperAnswer.Problem(title: "The restore of “\(name)” ended without saying how.", words: "", canTryAgain: false)
        default:
            if let problem = answer.problem {
                // Once files were being written, "didn't start" would be untrue: the folder can hold some of them.
                let what = hadBegun ? "ended before it had finished" : "didn't start"
                alert = HelperAnswer.Problem(title: "The restore of “\(name)” \(what). " + problem.title, words: problem.words, canTryAgain: problem.canTryAgain)
                // Where there are no words of restic's, the reason itself is what the page has.
                startReason = problem.title
            }
        }
    }

    /// The helper had said that files are being written, checked or moved.
    private var hadBegun: Bool { phase == .restoring || phase == .checking || phase == .moving }

    /// Where it restores to, with `~` for the home folder: the page says it from the start.
    public var placeText: String { tilde(place) }

    /// Stopped before a file was written: the helper took the empty folder away again, so there is nothing to finish.
    /// Not so for a finish: its folder holds what the restore before it wrote.
    public var leavesNothing: Bool { !isRunning && wasStopped && end == nil && !isFinish }

    /// The restore's page, as labelled values: its state in a few words, where it restores to, which backup it is from,
    /// and an error's own words.
    public func facts(now: Date, calendar: Calendar, locale: Locale, from source: String?) -> [BackupSidebar.Fact] {
        var facts = [BackupSidebar.Fact(label: "Status", value: panelLine(now: now, calendar: calendar, locale: locale)),
                     BackupSidebar.Fact(label: "To", value: placeText)]
        if let source { facts.append(BackupSidebar.Fact(label: "From", value: source)) }
        // Why a stopped restore has nothing to finish: said with the other values, where they are read.
        if leavesNothing {
            facts.append(BackupSidebar.Fact(label: "Files", value: "None restored"))
        } else if let counts = report?.countsText {
            // How many files ended in which way: what the table below lists one by one.
            facts.append(BackupSidebar.Fact(label: "Files", value: counts))
        }
        if let errorWords { facts.append(BackupSidebar.Fact(label: "Error", value: errorWords)) }
        return facts
    }

    // MARK: - while it runs

    /// The one line for the menu, and while it runs for the page's `Status`.
    public func line(now: Date, calendar: Calendar, locale: Locale) -> String {
        guard isRunning else { return endLine }
        switch phase {
        case nil, .preparing?: return "Starting the restore"
        case .waiting?:
            // The helper says "waiting" before every start of restic, and restic says nothing while it waits for a lock.
            guard let since = waitingSince, now.timeIntervalSince(since) >= RestoreActivity.patience else { return "Starting the restore" }
            return "The restore hasn't started. Waiting since \(TimeText.clock(since, calendar: calendar, locale: locale)). It starts by itself."
        case .restoring?: return hasProgress ? "Restoring \(files) of \(RestoreOffer.files(totalFiles))" : "Restoring"
        case .checking?: return "Checking the restored files"
        case .moving?: return "Putting the files in their place"
        }
    }

    /// How far it is, from 0 to 1. nil until the helper says: the bar has no share then.
    public var share: Double? {
        guard hasProgress, phase == .restoring || phase == .checking || phase == .moving else { return nil }
        // Neither count is ever above its total: `take` sees to that.
        if totalBytes > 0 { return Double(bytes) / Double(totalBytes) }
        return totalFiles > 0 ? Double(files) / Double(totalFiles) : nil
    }

    /// Whether "Cancel Restore" asks first: once files are being written.
    public var cancelAsksFirst: Bool {
        isRunning && (phase == .restoring || phase == .checking || phase == .moving)
    }

    public var cancelQuestion: Question {
        Question(title: "Stop the restore of “\(name)”?",
                 text: "A file that is being written may be left incomplete. You can finish the restore later.",
                 keep: "Keep Restoring", stop: "Stop Restore")
    }

    public var quitQuestion: Question {
        Question(title: "Quit and stop the restore?",
                 text: "The restore of “\(name)” stops with ResticBar. A file that is being written may be left incomplete. You can finish the restore later.",
                 keep: "Cancel", stop: "Stop and Quit")
    }

    // MARK: - at its end

    /// At any end, also a refused one, when there is anything to list.
    public var report: RestoreReport? {
        guard !isRunning else { return nil }
        let fromEnd: [RestoreReport.Kind: Int?] = [.failed: end?.failed, .unfinished: end?.unfinished, .leftAlone: end?.leftAlone,
                                                    .replaced: end?.replaced, .restored: end?.restored]
        let groups = RestoreReport.Kind.allCases.compactMap { kind -> RestoreReport.Group? in
            let count = max((fromEnd[kind] ?? nil) ?? 0, counts[kind] ?? 0)
            return count == 0 ? nil : RestoreReport.Group(kind: kind, count: count, rows: rows[kind] ?? [])
        }
        return groups.isEmpty ? nil : RestoreReport(groups: groups)
    }

    /// Whether everything that was to be restored was, with nothing to say besides.
    public var endedWell: Bool {
        !isRunning && end != nil && alert == nil && !wasStopped && report?.opensByItself != true
    }

    /// Finder shows the new folder by itself only after a good end, and only when the window is in front then.
    public func showsInFinder(windowInFront: Bool) -> Bool { endedWell && windowInFront }

    /// The sidebar's panel for the one restore there can be: what it is, and a short line. The whole of it, with the
    /// folder's path, is on the restore's own page.
    public var panelTitle: String { isRunning ? "Current Restore" : "Last Restore" }

    public func panelLine(now: Date, calendar: Calendar, locale: Locale) -> String {
        guard !isRunning else {
            // The sentence about waiting is for the page: the sidebar is narrow.
            if phase == .waiting, let since = waitingSince, now.timeIntervalSince(since) >= RestoreActivity.patience {
                return "Waiting since \(TimeText.clock(since, calendar: calendar, locale: locale))"
            }
            return line(now: now, calendar: calendar, locale: locale)
        }
        let restored = max(end?.restored ?? 0, counts[.restored] ?? 0)
        if endedWell { return "Restored \(RestoreOffer.files(restored))" }
        if end != nil, alert != nil { return "Ended with an error" }
        if end == nil { return wasStopped ? "Stopped" : hadBegun ? "Ended before it had finished" : "Didn't start" }
        let failed = max(end?.failed ?? 0, counts[.failed] ?? 0), unfinished = max(end?.unfinished ?? 0, counts[.unfinished] ?? 0)
        if unfinished > 0 { return "Didn't finish" }
        if failed > 0 { return "\(RestoreOffer.files(failed)) couldn't be restored" }
        return "Some items were skipped"
    }

    private var endLine: String {
        let restored = max(end?.restored ?? 0, counts[.restored] ?? 0)
        if endedWell { return "Restored \(RestoreOffer.files(restored)) to \(tilde(place))" }
        if end != nil, alert != nil { return "The restore of “\(name)” to \(tilde(place)) ended with an error" }
        if end == nil {
            if wasStopped { return "The restore of “\(name)” was stopped" }
            return hadBegun ? "The restore of “\(name)” ended before it had finished" : "The restore of “\(name)” didn't start"
        }
        let failed = max(end?.failed ?? 0, counts[.failed] ?? 0), unfinished = max(end?.unfinished ?? 0, counts[.unfinished] ?? 0)
        if unfinished > 0 { return "The restore of “\(name)” didn't finish: \(RestoreOffer.files(unfinished)) may be incomplete" }
        if failed > 0 { return "Restored \(RestoreOffer.files(restored)) to \(tilde(place)). \(RestoreOffer.files(failed)) couldn't be restored" }
        return "Restored \(RestoreOffer.files(restored)) to \(tilde(place)). Some items were skipped"
    }

    private func tilde(_ path: String) -> String {
        guard home != "/", PathText.isWithin(path, home) else { return path }
        return "~" + (PathText.relative(path, to: home) ?? "")
    }
}
