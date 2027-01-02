import ResticBarCore
import SwiftUI

/// The table on a restore's page: what happened to each file, or what was selected, with the same four columns whatever it lists.
/// How a file ended is its status, so the rows have no headings.
struct RestoreTable: View {
    let rows: [RestoreReport.Row]
    let more: String?
    let label: String
    let onCancel: () -> Void

    /// The report of a restore. Copy takes the restored files' whole paths.
    init(report: RestoreReport, onCancel: @escaping () -> Void = {}) {
        rows = report.rows
        more = report.moreText
        label = "Restore Report"
        self.onCancel = onCancel
    }

    /// Of a restore from before this start of the app, until its folder was looked at, what was selected: nothing stands
    /// under Size and Status. Copy takes each one's path in the backup.
    init(selected: [RestoreNotice.Selected], onCancel: @escaping () -> Void = {}) {
        rows = RestoreNotice.rows(selected)
        more = nil
        label = "Selected Items"
        self.onCancel = onCancel
    }

    var body: some View {
        // One name for the columns' widths: it is one table. By status at first, which has the failures on top.
        FileTable(rows: rows, more: more, label: label, first: .status, autosaveName: "backups-restore-report", onCancel: onCancel)
    }
}

extension RestoreReport.Row: FileRow {
    func text(in column: RestoreReport.Column) -> String {
        switch column {
        case .name: return name
        case .folder: return folder
        case .size: return sizeText
        case .status: return reason
        }
    }

    static func look(of column: RestoreReport.Column) -> FileColumn {
        switch column {
        case .name: return FileColumn(title: column.title, width: 280)
        case .folder: return FileColumn(title: column.title, width: 190)
        case .size: return FileColumn(title: column.title, startsAscending: column.startsAscending, width: 90, usual: [888_880_000_000, 888_800_000, 888, 0].map(TimeText.fileSize), isSize: true)
        case .status: return FileColumn(title: column.title, width: 244, usual: ["written", "unchecked", "notWritten", "notReached"].map { RestoreReport.status(.unfinished, why: $0) },
                                        truncates: .byTruncatingTail)
        }
    }

    static func sorted(_ rows: [RestoreReport.Row], by column: RestoreReport.Column, ascending: Bool) -> [RestoreReport.Row] {
        RestoreReport.sorted(rows, by: RestoreReport.Sort(column: column, ascending: ascending))
    }
}
