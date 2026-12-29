import Foundation

/// The words for a failed run, used by the messages for the owner and by the menu.
public enum ProblemText {
    /// What the menu says about a set's failure, after "<title>: ".
    public static func line(for result: LastResult) -> String {
        switch result.outcome {
        case .unreadable:
            return result.unreadable.count == 1 ? "1 file couldn't be read" : "\(result.unreadable.count) files couldn't be read"
        case .locked: return "the repository stayed locked"
        case .wrongPassword: return "the repository's password is wrong"
        case .noRepository: return "no repository at the address"
        case .noFullDiskAccess: return "no Full Disk Access"
        case .keychainRefused: return "no password from the keychain"
        case .badSettings: return "the settings were wrong"
        case .noFiles: return "there was nothing to back up"
        case .failed, .ok, .cancelled, .interrupted: return "the backup failed"
        }
    }

    /// The text of a message about a failed run.
    public static func message(for result: LastResult) -> String {
        switch result.outcome {
        case .unreadable:
            // Apple's own files that macOS kept closed in the same run are no failure, and were left out too.
            let besides = result.applesOwn.count > 0 ? ", and \(result.applesOwn.count) of Apple's own files, which don't count" : ""
            return line(for: result) + besides + ". A backup of everything else was stored."
        case .locked: return "The repository stayed locked for the whole wait. Nothing was backed up."
        case .wrongPassword: return "The repository's password is wrong. Nothing was backed up."
        case .noRepository: return "There is no repository at the address. Nothing was backed up."
        case .noFullDiskAccess:
            return "ResticBar has no Full Disk Access, so restic wasn't started. Grant it in System Settings > Privacy & Security > Full Disk Access."
        case .keychainRefused:
            // Which of the two it was, and why, in the run's own words.
            return result.message + " Nothing was backed up."
        case .noFiles:
            // With a backup in the repository it is one without a file.
            return result.message + (result.stored == nil ? " Nothing was backed up." : "")
        case .badSettings:
            let problems = result.message.split(separator: "\n", omittingEmptySubsequences: true)
            let first = problems.first.map(String.init) ?? "they can't be read"
            return "The settings are wrong: \(first)" + (problems.count > 1 ? " (and \(problems.count - 1) more)" : "")
        case .failed, .ok, .cancelled, .interrupted:
            if let first = result.message.split(separator: "\n", omittingEmptySubsequences: true).first {
                return String(first.prefix(maxMessageLength))
            }
            if let code = result.resticExitCode { return "restic ended with exit code \(code)." }
            return "restic didn't run."
        }
    }

    public static let maxMessageLength = 200

    /// Why there was nothing to back up. `folder` has "~" for the home folder.
    public static func missingFolder(_ folder: String) -> String { "The folder \(folder) isn't there." }
    public static let emptyBackup = "An empty backup was stored: everything in its folders is excluded, or they are empty."

    /// What the menu says about Apple's own files that macOS kept closed, after "<title>: ".
    public static func applesOwnLine(count: Int) -> String {
        count == 1 ? "1 of Apple's own files wasn't backed up" : "\(count) of Apple's own files weren't backed up"
    }

    /// What the window behind that line says, above the files. `ended` is when the run ended, in the menu's words.
    public static func applesOwnDetail(ended: String) -> String {
        "macOS keeps these files closed: to every program but the one that made them, or to everybody at times, as while the screen is locked. "
            + "restic couldn't read them in this backup's last run, which ended \(ended). They don't count as a failure."
    }

    /// Why an item couldn't be read: restic's words, and the item's class when it is one that closes a file.
    public static func reason(for item: LastResult.UnreadableItem) -> String {
        item.message + (ProtectedFiles.words(forClass: item.protectionClass).map { " · " + $0 } ?? "")
    }

    /// The same where the file's path stands beside it: restic's words from behind the path on.
    public static func reasonBesideTheFile(for item: LastResult.UnreadableItem) -> String {
        guard let path = item.message.range(of: item.item + ": ", options: .backwards), path.upperBound < item.message.endIndex else { return reason(for: item) }
        var short = item
        short.message = String(item.message[path.upperBound...])
        return reason(for: short)
    }

    /// The text of a message about a failed run for the phone. It leaves this Mac for another company's
    /// servers and a lock screen, so restic's own words stay out of it: they can hold the repository's
    /// address and its login name, and what is wrong with the settings can hold a path. Every text
    /// here is fixed words and a count.
    public static func phoneMessage(for result: LastResult) -> String {
        switch result.outcome {
        case .failed, .ok, .cancelled, .interrupted:
            return "The backup failed. restic's own words are in ResticBar's menu on the Mac."
        case .keychainRefused:
            return "The Mac's keychain didn't give ResticBar the repository's address or password. Nothing was backed up. Why is in ResticBar's menu on the Mac."
        case .badSettings:
            return "The settings are wrong. What is wrong is in ResticBar's menu on the Mac."
        case .noFiles:
            // The folder's name stays on the Mac.
            return "There was nothing to back up: a folder is missing, empty or excluded as a whole. Which one is in ResticBar's menu on the Mac."
        case .unreadable, .locked, .wrongPassword, .noRepository, .noFullDiskAccess:
            return message(for: result)
        }
    }

    public static func failureTitle(_ title: String) -> String { "Backup failed: \(title)" }
    public static func goodAgainTitle(_ title: String) -> String { "Backing up again: \(title)" }

    public static func goodAgainText(since: Date, zone: TimeZone, locale: Locale) -> String {
        var calendar = locale.calendar
        calendar.timeZone = zone
        return "The last backup ended well. It had failed since \(TimeText.full(since, calendar: calendar, locale: locale))."
    }

    /// What the menu says about an overdue backup, after "<title>: ".
    public static let overdueLine = "a backup is overdue"
    public static func overdueTitle(_ title: String) -> String { "Backup overdue: \(title)" }

    /// When the last run ended and when the next one was due, in the menu's words: "yesterday 3:00 PM".
    public static func overdueText(_ backup: LateBackup, now: Date, calendar: Calendar, locale: Locale) -> String {
        overdueText(backup) { TimeText.time($0, now: now, calendar: calendar, locale: locale) }
    }

    /// The same for a notification. It stands until somebody reads it, so its dates are whole.
    public static func overdueMessage(_ backup: LateBackup, calendar: Calendar, locale: Locale) -> String {
        overdueText(backup) { TimeText.full($0, calendar: calendar, locale: locale) }
    }

    private static func overdueText(_ backup: LateBackup, time: (Date) -> String) -> String {
        let due = time(backup.scheduled)
        if backup.lastOutcome == .interrupted { return "Its last run was cut off. The next was due \(due)." }
        if backup.lastOutcome == .badSettings { return "The settings were wrong at its last run. The next was due \(due)." }
        guard let ended = backup.lastEnded else { return "No backup of it has ended yet. The first was due \(due)." }
        return "Its last run ended \(time(ended)). The next was due \(due)."
    }
}
