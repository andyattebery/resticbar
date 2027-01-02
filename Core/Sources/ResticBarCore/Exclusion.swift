import Foundation

/// One choice of the menu "Exclude", for files that couldn't be read. It only fills the sheet with what is excluded: nothing counts
/// before that is saved.
public struct Exclusion: Equatable, Identifiable {
    /// The item's title.
    public let title: String
    /// What goes into the backup's own list, in restic's form.
    public let entries: [String]
    public var id: String { title }

    /// For the selected files: they themselves, their folder, and every file of their kind, there or, for files of several folders, in the
    /// whole backup. The entries mean what the title says, and nothing else.
    public static func choices(for files: [UnreadableFiles.Row], in set: Settings.BackupSet) -> [Exclusion] {
        var paths: [String] = [], known = Set<String>()
        for file in files where known.insert(file.path).inserted { paths.append(file.path) }
        guard let first = paths.first, files.allSatisfy({ $0.hasItsFolder }) else { return [] }
        var choices: [Exclusion] = []
        func offer(_ title: String, _ entries: [String]) {
            // None with a folder that the backup itself starts at: nothing would be left of it.
            if entries.allSatisfy({ LeftOut.problem($0, sets: [set]) == nil }) { choices.append(Exclusion(title: title + "…", entries: entries)) }
        }
        offer(paths.count == 1 ? quoted(PathText.name(first)) : "\(paths.count.formatted()) Selected Files", paths.map(LeftOut.line(chosen:)))

        let folders = Set(paths.map(PathText.parent)), folder = folders.count == 1 ? folders.first : nil
        if let folder { offer("Folder \(quoted(PathText.name(folder)))", [LeftOut.line(chosen: folder)]) }
        // What macOS takes for a name's ending, so "Report v1.2 final" has none. restic tells capitals apart.
        let endings = Set(paths.map { (PathText.name($0) as NSString).pathExtension })
        if endings.count == 1, let ending = endings.first, !ending.isEmpty {
            let kind = "*." + LeftOut.line(chosen: ending), what = "All \(quoted("." + ending)) Files"
            if let folder {
                offer(what + " in \(quoted(folder == "/" ? folder : PathText.name(folder)))", [(folder == "/" ? "" : LeftOut.line(chosen: folder)) + "/" + kind])
            } else {
                offer(what, [kind])
            }
        }
        return choices
    }

    /// A menu is as wide as its longest item, so a long name is cut in its middle: both ends say something.
    private static func quoted(_ name: String) -> String {
        name.count > maxNameLength ? "“\(name.prefix(maxNameLength / 2))…\(name.suffix(maxNameLength / 2))”" : "“\(name)”"
    }

    static let maxNameLength = 40
}
