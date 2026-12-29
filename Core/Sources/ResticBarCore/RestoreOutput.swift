import Foundation

/// One line of what `restic restore --json --verbose=2` prints.
enum RestoreLine: Equatable {
    enum Action: String { case restored, updated, unchanged }

    case status(bytes: Int, totalBytes: Int, files: Int, totalFiles: Int)
    /// restic names an item. The path is below the folder that is restored, and starts with "/".
    case named(Action, item: String)
    case summary
    /// Something that couldn't be restored, or that isn't as it should be. In the check at the end the path is a whole one.
    case error(item: String, message: String)
    case exitError(message: String)
    case notJSON(String)
    /// A kind of line or an action that this app doesn't know.
    case unknown(String)

    init(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), let json = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any] else {
            self = .notJSON(line)
            return
        }
        // restic leaves a number out when it is 0.
        func number(_ key: String) -> Int { (json[key] as? NSNumber)?.intValue ?? 0 }
        let item = json["item"] as? String
        switch json["message_type"] as? String {
        case "status":
            self = .status(bytes: number("bytes_restored"), totalBytes: number("total_bytes"), files: number("files_restored"), totalFiles: number("total_files"))
        case "verbose_status":
            if let action = (json["action"] as? String).flatMap(Action.init), let item, PathText.isAbsolute(item) {
                self = .named(action, item: item)
            } else {
                self = .unknown(line)
            }
        case "summary":
            self = .summary
        case "error":
            self = .error(item: item ?? "", message: (json["error"] as? [String: Any])?["message"] as? String ?? "")
        case "exit_error":
            self = .exitError(message: json["message"] as? String ?? "")
        default:
            self = .unknown(line)
        }
    }
}

/// What one run of `restic restore` came to.
struct RestoreOutcome {
    var code: Int32 = 0
    var named: [String: RestoreLine.Action] = [:]
    /// By the path that restic gave.
    var errors: [String: String] = [:]
    var unknown: [String] = []
    /// restic went through all of it. Dates and permissions are set by then, and only the check comes after.
    var hasSummary = false

    /// A line of restic's stdout, where every line is JSON.
    mutating func take(_ line: RestoreLine) {
        switch line {
        case .named(let action, let item): named[item] = action
        case .summary: hasSummary = true
        case .unknown(let text), .notJSON(let text): unknown.append(text)
        case .status, .error, .exitError: break
        }
    }

    /// A line of restic's stderr, where there is plain text too.
    mutating func takeError(_ line: RestoreLine) {
        if case .error(let item, let message) = line { errors[item] = errors[item] ?? message }
    }

    /// What went wrong with an item. While it restores, restic names it by its path below the folder that is restored, and in the
    /// check at the end by its whole path. The two pipes aren't read in step, so when the check began can't be told from here.
    func error(of item: String, target: String) -> String? {
        errors[item] ?? errors[PathText.join(target, item)]
    }
}
