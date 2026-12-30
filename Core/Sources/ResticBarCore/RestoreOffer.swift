import Foundation

/// The sheet that asks before a restore: what is restored, where to, and what the helper's check says about it.
/// In this version the place is always a new folder.
public struct RestoreOffer: Equatable {
    /// Something that will be left alone, with why.
    public struct LeftAlone: Equatable, Identifiable {
        public var path: String
        public var why: String
        public var id: String { path }
    }

    public enum Check: Equatable {
        /// The helper hasn't answered yet.
        case counting
        case counted(files: Int, bytes: Int)
        /// It wouldn't be safe or right, with the helper's reason.
        case refused(String)
        /// The check itself couldn't be made.
        case failed(HelperAnswer.Problem)
    }

    public static let lostLine = "Restored files lose their creation date, their locked and hidden flags, and access control lists."
    public static let runningLine = "A restore is running. This one can start when it has ended."
    public static let unfinishedLine = "An earlier restore didn't finish. Finish it or leave it unfinished first."

    /// `Restore “notes”`, or `Restore 3 Items`.
    public let title: String
    /// What stands in the progress line and in the questions: `notes`, or `3 items`.
    public let name: String
    public let backupTime: Date
    public let request: RestoreRequest
    public private(set) var check = Check.counting
    public private(set) var leftAlone: [LeftAlone] = []

    /// The new folder's whole path.
    public var place: String { request.place }

    /// Why Restore can't be clicked though the counts are there, or nil.
    public static func blockedLine(unfinished: Bool, running: Bool) -> String? {
        unfinished ? unfinishedLine : running ? runningLine : nil
    }

    /// - `selection`: the selected rows' paths. Empty: the folder that is shown is restored.
    /// - `shown`, `shownTitle`: the folder that is shown, and its name or the root's title. `contents` is what is directly in
    ///   it, which is what is restored where the folder is the whole disk's root, which no restore can name.
    /// - `setTitle`: nil for a backup that belongs to no set.
    /// - `exists`: whether something is at a path on the Mac.
    public init?(backup: String, time: Date, setTitle: String?, selection: [String], shown: String, shownTitle: String, contents: [String],
                 home: String, zone: TimeZone, exists: (String) -> Bool) {
        // A row inside a folder that is selected too comes with its folder: the helper restores it once.
        var items = selection.sorted { $0.utf8.count < $1.utf8.count }.reduce(into: [String]()) { kept, item in
            if !kept.contains(where: { PathText.isWithin(item, $0) }) { kept.append(item) }
        }.sorted()
        if items.isEmpty { items = shown == "/" ? contents.sorted() : [shown] }
        guard !items.isEmpty else { return nil }
        if selection.isEmpty || items.count == 1 {
            let one = selection.isEmpty ? shownTitle : PathText.name(items[0])
            title = "Restore “\(one)”"
            name = one
        } else {
            title = "Restore \(items.count) Items"
            name = "\(items.count) items"
        }
        backupTime = time
        let base = PathText.join(PathText.join(home, "Restored"), RestoreOffer.folderName(time: time, setTitle: setTitle, zone: zone))
        var place = base
        var number = 2
        // Always a folder that isn't there yet: a second restore from the same backup gets a number.
        while exists(place) {
            place = "\(base) \(number)"
            number += 1
        }
        request = RestoreRequest(backup: backup, items: items, place: place, new: true)
    }

    /// `2026-12-26 14-00 Home`: the backup's time as `TimeText.stamp` has it, with "-" for ":", and the set's title with "/"
    /// and ":" as "-", which would make one folder more or read as one. `Backup` without a set.
    public static func folderName(time: Date, setTitle: String?, zone: TimeZone) -> String {
        let clean = { (text: String) in text.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
        let title = setTitle.map(clean) ?? ""
        return clean(TimeText.stamp(time, zone: zone)) + " " + (title.isEmpty ? "Backup" : title)
    }

    /// A line of `restore check`.
    public mutating func take(_ line: HelperLine) {
        switch line.type {
        case .counts:
            // `files` counts links too.
            check = .counted(files: line.files ?? 0, bytes: line.bytes ?? 0)
        case .leftAlone:
            if let path = line.path { leftAlone.append(LeftAlone(path: path, why: RestoreOffer.words(why: line.why))) }
        default: break
        }
    }

    /// The check has ended. After a good end without `counts` nothing is known, and nothing can be restored.
    public mutating func ended(_ answer: HelperAnswer) {
        switch answer {
        case .done:
            if case .counting = check { check = .failed(HelperAnswer.Problem(title: "The check didn't say what would be restored.", words: "", canTryAgain: true)) }
        case .refused(let why): check = .refused(why)
        case .stopped: break
        default:
            if let problem = answer.problem { check = .failed(problem) }
        }
    }

    /// Restore can be clicked once the counts are there, and not while an earlier restore is unfinished or one runs.
    public func canRestore(unfinished: Bool, running: Bool) -> Bool {
        if case .counted = check { return !unfinished && !running }
        return false
    }

    /// `214 files, 38.0 MB, from the backup of Dec 26, 2026 at 2:00 PM`. nil until the counts are there.
    public func summary(calendar: Calendar, locale: Locale) -> String? {
        guard case .counted(let files, let bytes) = check else { return nil }
        return "\(RestoreOffer.files(files)), \(TimeText.size(bytes)), from the backup of \(TimeText.full(backupTime, calendar: calendar, locale: locale))"
    }

    static func files(_ count: Int) -> String { count == 1 ? "1 file" : "\(count) files" }

    /// Why the helper leaves something alone, in the window's words.
    public static func words(why: String?) -> String {
        switch why {
        case "otherKind": return "already exists"
        case "link": return "already exists"
        case "unreadable": return "can't read existing item"
        case "cantBeRestored": return "unsupported file type"
        case "appeared": return "appeared during restore"
        case "changedMeanwhile": return "changed during restore"
        case "notInTheBackupBefore": return "not in last backup"
        case "locked": return "locked"
        case "gone": return "deleted"
        case "unchanged": return "unchanged"
        case let other?: return other
        case nil: return ""
        }
    }
}
