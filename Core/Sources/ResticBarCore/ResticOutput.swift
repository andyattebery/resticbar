import Foundation

/// restic's progress, from one "status" line.
public struct ResticStatus: Codable, Equatable {
    public var percentDone: Double
    public var secondsRemaining: Int?
    public var bytesDone: Int
    public var totalBytes: Int
    public var filesDone: Int
    public var totalFiles: Int
    public var errorCount: Int

    public init(percentDone: Double, secondsRemaining: Int?, bytesDone: Int, totalBytes: Int,
                filesDone: Int, totalFiles: Int, errorCount: Int) {
        self.percentDone = percentDone
        self.secondsRemaining = secondsRemaining
        self.bytesDone = bytesDone
        self.totalBytes = totalBytes
        self.filesDone = filesDone
        self.totalFiles = totalFiles
        self.errorCount = errorCount
    }
}

/// What a backup stored, from restic's "summary" line.
public struct ResticSummary: Codable, Equatable {
    public var snapshotId: String?
    public var filesNew: Int
    public var filesChanged: Int
    public var dataAdded: Int
    public var totalFilesProcessed: Int
    public var totalBytesProcessed: Int
    public var totalDuration: Double

    public init(snapshotId: String?, filesNew: Int, filesChanged: Int, dataAdded: Int,
                totalFilesProcessed: Int, totalBytesProcessed: Int, totalDuration: Double) {
        self.snapshotId = snapshotId
        self.filesNew = filesNew
        self.filesChanged = filesChanged
        self.dataAdded = dataAdded
        self.totalFilesProcessed = totalFilesProcessed
        self.totalBytesProcessed = totalBytesProcessed
        self.totalDuration = totalDuration
    }
}

/// One line of what restic printed.
public enum ResticLine: Equatable {
    case status(ResticStatus)
    case summary(ResticSummary)
    /// An item restic couldn't read.
    case unreadable(item: String, message: String)
    /// The last line after a fatal error.
    case exitError(code: Int, message: String)
    /// JSON of a kind this app has no use for.
    case passedOver
    /// Not JSON: it goes to the log.
    case notJSON(String)
}

public enum ResticOutput {
    /// restic leaves a field out when it holds 0 or "", so every number that is missing counts as 0.
    public static func parse(line: String) -> ResticLine {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data), let json = object as? [String: Any],
              let type = json["message_type"] as? String else {
            return .notJSON(line)
        }
        switch type {
        case "status":
            let done = int(json["bytes_done"]), total = int(json["total_bytes"])
            return .status(ResticStatus(
                percentDone: double(json["percent_done"]),
                // restic counts the total before it reads. Once files that grew since have taken it past that, its time left is a
                // number below zero that became a giant one.
                secondsRemaining: done > total ? nil : json["seconds_remaining"].map { int($0) },
                bytesDone: done,
                totalBytes: total,
                filesDone: int(json["files_done"]),
                totalFiles: int(json["total_files"]),
                errorCount: int(json["error_count"])))
        case "summary":
            return .summary(ResticSummary(
                snapshotId: json["snapshot_id"] as? String,
                filesNew: int(json["files_new"]),
                filesChanged: int(json["files_changed"]),
                dataAdded: int(json["data_added"]),
                totalFilesProcessed: int(json["total_files_processed"]),
                totalBytesProcessed: int(json["total_bytes_processed"]),
                totalDuration: double(json["total_duration"])))
        case "error":
            // From restic's estimate of the size, which goes through the folders on its own. What is missing in the backup comes from the
            // backup itself, and a folder that can't be listed would count twice.
            if json["during"] as? String == "scan" { return .passedOver }
            let message: String
            if let error = json["error"] as? [String: Any] {
                message = error["message"] as? String ?? ""
            } else {
                message = json["error"] as? String ?? ""
            }
            return .unreadable(item: json["item"] as? String ?? "", message: message)
        case "exit_error":
            return .exitError(code: int(json["code"]), message: json["message"] as? String ?? "")
        default:
            return .passedOver
        }
    }

    /// A line as the log should hold it: the message of a last line after a fatal error, and else the line itself.
    public static func readable(line: String) -> String {
        if case .exitError(_, let message) = parse(line: line) { return message }
        return line
    }

    private static func int(_ value: Any?) -> Int {
        (value as? NSNumber)?.intValue ?? 0
    }

    private static func double(_ value: Any?) -> Double {
        (value as? NSNumber)?.doubleValue ?? 0
    }
}
