import Foundation

/// How many backups a search reads at once. Each has a restic of its own, which keeps one core busy and holds the backup's
/// folders in memory. How much that is differs a lot from one repository to another, so the first backup is searched alone and
/// says it.
public enum SearchWidth {
    /// `peak` is the most memory that the first one's restic took, in bytes. 0: macOS didn't say, and nothing is risked.
    public static func of(peak: Int) -> Int {
        let process = ProcessInfo.processInfo
        return of(peak: peak, memory: Int(process.physicalMemory), cores: process.activeProcessorCount)
    }

    /// As many as fit into an eighth of the Mac's memory, at most half of its cores, and at least one.
    static func of(peak: Int, memory: Int, cores: Int) -> Int {
        guard peak > 0 else { return 1 }
        return max(1, min(memory / 8 / peak, cores / 2))
    }
}
