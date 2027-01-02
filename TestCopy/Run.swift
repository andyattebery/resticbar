import Foundation

/// One run of the test copy, by the arguments that `scripts/test-copy.sh` gives it: `-run <folder>` and, for a part of
/// the trial, `-trial <name>`.
enum Run {
    /// Everything that a run works on: the made-up home, the repositories, restic's cache, its notes.
    static let folder = UserDefaults.standard.string(forKey: "run") ?? ""
    /// nil: it is open for a person.
    static let trial = UserDefaults.standard.string(forKey: "trial")

    static func path(_ name: String) -> String { folder + "/" + name }

    private static let lock = NSLock()

    /// What happens goes into a file, for whoever looks from outside. It stands for macOS's log too.
    static func note(_ text: String) {
        lock.withLock {
            let file = path("notes.txt")
            if !FileManager.default.fileExists(atPath: file) { FileManager.default.createFile(atPath: file, contents: nil) }
            guard let handle = FileHandle(forWritingAtPath: file) else { return }
            handle.seekToEndOfFile()
            handle.write(Data((text + "\n").utf8))
            try? handle.close()
        }
    }
}
