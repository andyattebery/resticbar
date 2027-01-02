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
            if let unreachable = unreachable(result.message) { return unreachable }
            if let first = result.message.split(separator: "\n", omittingEmptySubsequences: true).first {
                return String(first.prefix(maxMessageLength))
            }
            return withoutWords(result)
        }
    }

    /// Why a backup failed, in one sentence: the text of the alert behind the menu's line. What to do about it is the alert's button, and
    /// since when it fails is for the menu. The window with the files says it of those, and the settings window of wrong settings.
    public static func reason(for result: LastResult) -> String {
        switch result.outcome {
        case .locked: return "The repository is locked."
        case .wrongPassword: return "The repository password is incorrect."
        case .noRepository: return "The repository can’t be found."
        case .noFullDiskAccess: return "ResticBar needs Full Disk Access."
        case .keychainRefused: return result.keychain?.reason ?? result.message
        case .noFiles: return result.message
        case .unreadable, .badSettings: return message(for: result)
        case .failed, .ok, .cancelled, .interrupted:
            if let unreachable = unreachable(result.message) { return unreachable }
            let words = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty { return withoutWords(result) }
            return words.count > maxReasonLength ? words.prefix(maxReasonLength) + "…" : words
        }
    }

    /// restic's words can be a screen long. The log has all of them.
    static let maxReasonLength = 600

    /// A failure of restic's that it said nothing about.
    private static func withoutWords(_ result: LastResult) -> String {
        result.resticExitCode.map { "restic exited with code \($0)." } ?? "restic couldn’t be started."
    }

    /// Why the server wasn't reached, in the words that a failed ping has too. nil for any other failure, as of a server that answered
    /// something else. `dial tcp` is what Go's network library, which restic uses, says of a connection that couldn't be opened, and the
    /// reason stands at the end of that line.
    private static func unreachable(_ message: String) -> String? {
        guard let line = message.split(separator: "\n", omittingEmptySubsequences: true).first, line.contains("dial tcp"),
              let colon = line.range(of: ": ", options: .backwards), colon.upperBound < line.endIndex else { return nil }
        let reason = String(line[colon.upperBound...])
        let known = ["no such host": "server not found", "i/o timeout": "timed out", "operation timed out": "timed out", "network is unreachable": "no network connection"]
        return "The repository can’t be reached: \(known[reason] ?? reason)."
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

    /// The title of the sheet with them.
    public static func applesOwnLine(count: Int) -> String {
        applesOwnCount(count) + " skipped"
    }

    /// Why a file couldn't be read, beside its name: restic's words from behind the path on. For one that macOS keeps closed they say
    /// little, and its class says why.
    static func reason(for item: LastResult.UnreadableItem) -> String {
        var words = item.message
        if let path = words.range(of: item.item + ": ", options: .backwards), path.upperBound < words.endIndex { words = String(words[path.upperBound...]) }
        if words == "operation not permitted", let closed = ProtectedFiles.words(forClass: item.protectionClass) { return closed }
        return words.prefix(1).uppercased() + words.dropFirst()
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

    /// The alert's title for a failure.
    public static func alertTitle(_ title: String) -> String { "“\(title)” couldn’t be backed up." }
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

    public static func overdueAlertTitle(_ title: String) -> String { "The backup of “\(title)” is overdue." }

    /// The alert's text: when it was due, and what more there is to know of the last attempt.
    public static func overdueReason(_ backup: LateBackup, now: Date, calendar: Calendar, locale: Locale) -> String {
        "It was due \(TimeText.time(backup.scheduled, now: now, calendar: calendar, locale: locale))."
            + (backup.lastOutcome == .interrupted ? " The last attempt was interrupted." : backup.lastEnded == nil ? " No backup has finished yet." : "")
    }

    /// A notification's text: when the last run ended, and when the next one was due. It stands until somebody reads it, so its dates are
    /// whole.
    public static func overdueMessage(_ backup: LateBackup, calendar: Calendar, locale: Locale) -> String {
        func time(_ date: Date) -> String { TimeText.full(date, calendar: calendar, locale: locale) }
        let due = time(backup.scheduled)
        if backup.lastOutcome == .interrupted { return "The last attempt was interrupted. The next was due \(due)." }
        if backup.lastOutcome == .badSettings { return "The last attempt failed with a settings error. The next was due \(due)." }
        guard let ended = backup.lastEnded else { return "No backup has finished yet. The first was due \(due)." }
        return "The last attempt ended \(time(ended)). The next was due \(due)."
    }
}
