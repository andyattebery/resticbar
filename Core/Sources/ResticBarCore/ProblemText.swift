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
        case .badSettings: return "the settings file was wrong"
        case .failed, .ok, .cancelled, .interrupted: return "the backup failed"
        }
    }

    /// The text of a message about a failed run.
    public static func message(for result: LastResult) -> String {
        switch result.outcome {
        case .unreadable:
            return line(for: result) + ". A backup of everything else was stored."
        case .locked: return "The repository stayed locked for the whole wait. Nothing was backed up."
        case .wrongPassword: return "The repository's password is wrong. Nothing was backed up."
        case .noRepository: return "There is no repository at the address. Nothing was backed up."
        case .noFullDiskAccess:
            return "ResticBar has no Full Disk Access, so restic wasn't started. Grant it in System Settings > Privacy & Security > Full Disk Access."
        case .badSettings:
            let problems = result.message.split(separator: "\n", omittingEmptySubsequences: true)
            let first = problems.first.map(String.init) ?? "it can't be read"
            return "The settings file is wrong: \(first)" + (problems.count > 1 ? " (and \(problems.count - 1) more)" : "")
        case .failed, .ok, .cancelled, .interrupted:
            if let first = result.message.split(separator: "\n", omittingEmptySubsequences: true).first {
                return String(first.prefix(maxMessageLength))
            }
            if let code = result.resticExitCode { return "restic ended with exit code \(code)." }
            return "restic didn't run."
        }
    }

    public static let maxMessageLength = 200

    /// The text of a message about a failed run for the phone. It leaves this Mac for another company's
    /// servers and a lock screen, so restic's own words stay out of it: they can hold the repository's
    /// address and its login name, and what is wrong with the settings can hold a path. Every text
    /// here is fixed words and a count.
    public static func phoneMessage(for result: LastResult) -> String {
        switch result.outcome {
        case .failed, .ok, .cancelled, .interrupted:
            return "The backup failed. restic's own words are in ResticBar's menu on the Mac."
        case .badSettings:
            return "The settings file is wrong. What is wrong is in ResticBar's menu on the Mac."
        case .unreadable, .locked, .wrongPassword, .noRepository, .noFullDiskAccess:
            return message(for: result)
        }
    }

    public static func failureTitle(_ title: String) -> String { "Backup failed: \(title)" }
    public static func goodAgainTitle(_ title: String) -> String { "Backing up again: \(title)" }

    public static func goodAgainText(since: Date, zone: TimeZone) -> String {
        "The last backup ended well. It had failed since \(TimeText.stamp(since, zone: zone))."
    }
}
