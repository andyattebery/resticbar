import Foundation

/// The words about a restore into a new folder that didn't finish, for the sidebar's panel and the restore's page, from
/// its record: the restore, its folder and how much it was.
public enum RestoreNotice {
    /// What is restored, as a restore that runs is named: `notes`, or `3 items`.
    public static func name(_ record: RestoreRecord) -> String {
        record.items.count == 1 ? PathText.name(record.items[0]) : "\(record.items.count) items"
    }

    /// The sidebar's panel for it: `“notes” didn't finish`, or `3 items didn't finish`.
    public static func panelLine(_ record: RestoreRecord) -> String {
        (record.items.count == 1 ? "“\(name(record))”" : name(record)) + " didn't finish"
    }

    /// The restore's page for one that didn't finish, as labelled values. `Files` is how many it was to restore, by the
    /// record; when a report says how they ended, it is those counts instead: `Files: 6 not restored, 6 restored`.
    /// `error` is what the restore's own end said, when this start of the app ran it; a refused finish's reason comes first.
    public static func facts(_ record: RestoreRecord, home: String, from source: String?, refused: String?, counts: String? = nil, error: String? = nil,
                             calendar: Calendar, locale: Locale) -> [BackupSidebar.Fact] {
        let number = NumberFormatter()
        number.numberStyle = .decimal
        number.locale = locale
        func text(_ count: Int) -> String { number.string(from: NSNumber(value: count)) ?? String(count) }
        var facts = [BackupSidebar.Fact(label: "Status", value: refused == nil ? "Unfinished" : "Can't be finished"),
                     BackupSidebar.Fact(label: "Files", value: counts ?? text(record.files))]
        facts += [BackupSidebar.Fact(label: "Size", value: TimeText.size(record.bytes)),
                     BackupSidebar.Fact(label: "To", value: tilde(record.place, home: home))]
        if let source { facts.append(BackupSidebar.Fact(label: "From", value: source)) }
        facts.append(BackupSidebar.Fact(label: "Started", value: TimeText.full(record.started, calendar: calendar, locale: locale)))
        if let words = refused ?? error { facts.append(BackupSidebar.Fact(label: "Error", value: words)) }
        return facts
    }

    /// One thing that was selected for the restore: its name, and the folder it is in, with `~` for the home folder.
    public struct Selected: Equatable, Identifiable {
        public var id: String
        public var name: String
        public var folder: String
    }

    public static func selected(_ record: RestoreRecord, home: String) -> [Selected] {
        record.items.map { Selected(id: $0, name: PathText.name($0), folder: tilde(PathText.parent($0), home: home)) }
    }

    /// What the folder of a restore that didn't finish holds now, from the lines of `restore look`: one group, the files
    /// that aren't finished, each with its folder in the backup, its size there and what was found. nil without a file.
    public static func looked(_ lines: [HelperLine], home: String) -> RestoreReport? {
        var rows: [RestoreReport.Row] = []
        for line in lines where line.type == .result {
            guard let path = line.path else { continue }
            rows.append(RestoreReport.Row(id: rows.count, name: PathText.name(path), folder: tilde(PathText.parent(line.source ?? path), home: home),
                                          reason: RestoreReport.status(.unfinished, why: line.why), path: path, size: line.size))
        }
        return rows.isEmpty ? nil : RestoreReport(groups: [RestoreReport.Group(kind: .unfinished, count: rows.count, rows: rows)])
    }

    /// What was selected, as rows of the table that a report has too: the name and the folder in the backup. What "Copy"
    /// takes is the path in the backup: where its files are in the restore's folder isn't known from the record.
    public static func rows(_ selected: [Selected]) -> [RestoreReport.Row] {
        selected.enumerated().map { RestoreReport.Row(id: $0.offset, name: $0.element.name, folder: $0.element.folder, reason: "", path: $0.element.id) }
    }

    /// The notices about an earlier restore aren't shown while one runs: the restore's panel has the word then.
    public static func isShown(restoring: Bool) -> Bool { !restoring }

    /// The record is there and can't be read.
    public static let unreadableTitle = "A restore's record can't be read"

    /// What that means, where the file is, and what "Put Aside" does.
    public static func unreadableText(file: String, home: String) -> String {
        "A restore into a new folder under ~/Restored may have left a file incomplete, and the record that says which folder is damaged or of another "
            + "version: \(tilde(file, home: home)). Put Aside renames that file and keeps it. A new restore can start either way."
    }

    private static func tilde(_ path: String, home: String) -> String {
        guard home != "/", PathText.isWithin(path, home) else { return path }
        return "~" + (PathText.relative(path, to: home) ?? "")
    }
}
