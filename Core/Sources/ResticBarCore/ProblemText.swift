import Foundation

/// The words for a failed run, used by the messages for the owner and by the menu.
public enum ProblemText {
    /// What the menu says about a set's failure, after "<title>: ".
    public static func line(for result: LastResult) -> String {
        switch result.outcome {
        case .unreadable:
            return "\(RestoreOffer.files(result.unreadable.count)) couldn’t be read"
        case .locked: return "repository locked"
        case .wrongPassword: return "incorrect repository password"
        case .noRepository: return "repository not found"
        case .noFullDiskAccess: return "no Full Disk Access"
        case .keychainRefused: return "keychain couldn’t be read"
        case .badSettings: return "settings error"
        case .noFiles: return "nothing to back up"
        case .failed, .ok, .cancelled, .interrupted: return "backup failed"
        }
    }

    /// The text of a message about a failed run.
    public static func message(for result: LastResult) -> String {
        switch result.outcome {
        case .unreadable:
            return line(for: result) + ". Everything else was backed up."
        case .locked: return "Timed out waiting for the locked repository. Nothing was backed up."
        case .wrongPassword: return "Incorrect repository password. Nothing was backed up."
        case .noRepository: return "The repository can’t be found. Nothing was backed up."
        case .noFullDiskAccess:
            return "ResticBar needs Full Disk Access to back up. Turn it on in System Settings > Privacy & Security > Full Disk Access."
        case .keychainRefused:
            // Which of the two it was, and why, in the run's own words.
            return result.message + " Nothing was backed up."
        case .noFiles:
            // With a backup in the repository it is one without a file.
            return result.message + (result.stored == nil ? " Nothing was backed up." : "")
        case .badSettings:
            let problems = result.message.split(separator: "\n", omittingEmptySubsequences: true)
            let first = problems.first.map(String.init) ?? "they can’t be read"
            return "Settings error: \(first)" + (problems.count > 1 ? " (and \(problems.count - 1) more)" : "")
        case .failed, .ok, .cancelled, .interrupted:
            if let first = result.message.split(separator: "\n", omittingEmptySubsequences: true).first {
                return String(first.prefix(maxMessageLength))
            }
            if let code = result.resticExitCode { return "restic exited with code \(code)." }
            return "restic couldn’t be started."
        }
    }

    /// A reason as a sentence of its own, as an alert has it: "Another restore is in progress."
    public static func sentence(_ reason: String) -> String {
        reason.isEmpty ? "" : reason.prefix(1).uppercased() + reason.dropFirst() + (".!?".contains(reason.last ?? " ") ? "" : ".")
    }

    public static let maxMessageLength = 200

    /// Why there was nothing to back up. `folder` has "~" for the home folder.
    public static func missingFolder(_ folder: String) -> String { "The folder “\(folder)” can’t be found." }
    public static let emptyBackup = "The backup contains no files: its folders are empty or everything in them is excluded."

    /// How many of Apple's own files macOS kept closed, as the settings window has it beside "Skipped".
    public static func applesOwnCount(_ count: Int) -> String { count == 1 ? "1 protected macOS file" : "\(count.formatted()) protected macOS files" }

    /// The title of the window "Details" about them.
    public static func applesOwnLine(count: Int) -> String {
        applesOwnCount(count) + " skipped"
    }

    /// What that window says above the files. `ended` is when the run ended, in the menu's words.
    public static func applesOwnDetail(ended: String) -> String {
        "macOS lets no other app open these files, or none while the Mac is locked. "
            + "They were skipped in the backup of \(ended), which isn’t counted as a failure."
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
            return "The backup failed. See ResticBar on your Mac for details."
        case .keychainRefused:
            return "The repository address or password couldn’t be read from the keychain. Nothing was backed up. See ResticBar on your Mac for details."
        case .badSettings:
            return "ResticBar has a settings error. Nothing was backed up. See ResticBar on your Mac for details."
        case .noFiles:
            // The folder's name stays on the Mac.
            return "Nothing to back up: a folder is missing, empty, or excluded. See ResticBar on your Mac for details."
        case .unreadable, .locked, .wrongPassword, .noRepository, .noFullDiskAccess:
            return message(for: result)
        }
    }

    public static func failureTitle(_ title: String) -> String { "Backup failed: \(title)" }
    public static func goodAgainTitle(_ title: String) -> String { "Backup succeeded: \(title)" }

    public static func goodAgainText(since: Date, zone: TimeZone, locale: Locale) -> String {
        var calendar = locale.calendar
        calendar.timeZone = zone
        return "Backups had been failing since \(TimeText.full(since, calendar: calendar, locale: locale))."
    }

    /// What the menu says about an overdue backup, after "<title>: ".
    public static let overdueLine = "backup overdue"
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
        if backup.lastOutcome == .interrupted { return "The last attempt was interrupted. The next was due \(due)." }
        if backup.lastOutcome == .badSettings { return "The last attempt failed with a settings error. The next was due \(due)." }
        guard let ended = backup.lastEnded else { return "No backup has finished yet. The first was due \(due)." }
        return "The last attempt ended \(time(ended)). The next was due \(due)."
    }
}
