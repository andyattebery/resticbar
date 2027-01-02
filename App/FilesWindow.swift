import AppKit
import ResticBarCore
import SwiftUI

/// What the window with the files that couldn't be read shows, and what can be done with the selected ones. What that is, the core
/// says. Main thread only, but for what runs on its queue.
final class FilesModel: ObservableObject {
    /// What can be done now, for the toolbar and the File menu alike.
    struct Can: Equatable {
        var showInFinder = false
        var exclude: [Exclusion] = []
    }

    /// The backup that was clicked last, by its set's name. There is one window for all of them.
    private(set) var set: String?
    /// What shows. It stays when the state has nothing to say about it, as after a later failure of another kind.
    @Published private(set) var report: UnreadableFiles.Report?
    @Published private(set) var can = Can()
    /// The choice of "Exclude" that the sheet is open for.
    @Published var excluding: Exclusion?
    /// The settings with their lists, as they are saved. nil while they weren't read, or are wrong.
    @Published private(set) var values: SettingsValues?

    /// The File menu's commands are for this window alone: they can be chosen only while it is in front.
    var onMenuChanged: (Can) -> Void = { _ in }

    private let editor = SettingsEditor(locations: Surroundings.locations)
    private let reading = DispatchQueue(label: "files-lists")
    private var inputs: StatusInputs?
    /// The report with every file in it, and the entries that its files were last held against.
    private var whole: UnreadableFiles.Report?
    private var entries: [String] = []
    private var selected: [UnreadableFiles.Row] = []
    private var isFront = false

    private var backup: SavedSettings.BackupSet? { self.set.flatMap { values?.settings.set(named: $0) } }

    /// A click: the window is about this backup from here on. Not while entries for another one stand in its sheet and aren't saved: then
    /// it only comes to the front.
    func show(_ name: String) {
        if name != set {
            guard excluding == nil else { return }
            set = name
            whole = nil
            report = nil
        }
        update()
        readTheLists()
    }

    /// The state that the menu is made from. After a full read the settings can be others too.
    func take(_ inputs: StatusInputs, everythingRead: Bool) {
        self.inputs = inputs
        guard set != nil else { return }
        update()
        if everythingRead { readTheLists() }
    }

    func setFront(_ isFront: Bool) {
        self.isFront = isFront
        if isFront, set != nil { readTheLists() }
        onMenuChanged(isFront ? can : Can())
    }

    /// What is selected is the table's to say, also after its rows have changed.
    func select(_ rows: [UnreadableFiles.Row]) {
        selected = rows
        say()
    }

    /// The settings window takes no state while it is closed, so this window reads for itself. Called on the main thread.
    private func readTheLists() {
        reading.async {
            let state = self.editor.state()
            DispatchQueue.main.async {
                // Wrong by now: what was read before still says what this window shows. Nothing can be saved then, and the sheet says so.
                guard case .right(let values) = state, values != self.values else { return }
                self.values = values
                // An installer's run can take the backup away while its sheet is open.
                if self.backup == nil { self.excluding = nil }
                self.update()
            }
        }
    }

    private func update() {
        guard let set, let inputs else { return }
        let entries = values?.lists(of: set).flatMap { $0.entries } ?? self.entries
        let next = UnreadableFiles.report(of: set, in: inputs, home: Surroundings.locations.home.path) ?? whole
        // Hundreds of files against a hundred entries: only when either has changed.
        if next != whole || entries != self.entries {
            whole = next
            self.entries = entries
            report = next?.excluding(entries)
        }
        say()
    }

    private func say() {
        let next = Can(showInFinder: UnreadableFiles.canShowInFinder(selected), exclude: choices(for: selected))
        guard next != can else { return }
        can = next
        if isFront { onMenuChanged(next) }
    }

    private func choices(for rows: [UnreadableFiles.Row]) -> [Exclusion] { backup.map { Exclusion.choices(for: rows, in: $0) } ?? [] }

    // MARK: - what can be done

    func showInFinder() { FilesModel.showInFinder(selected) }

    static func showInFinder(_ rows: [UnreadableFiles.Row]) {
        switch UnreadableFiles.inFinder(rows, exists: FilesModel.isThere) {
        case .files(let paths)?: NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        case .folder(let path)?:
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            // A package, such as a photo library, would open in its own app.
            if NSWorkspace.shared.isFilePackage(atPath: path) { NSWorkspace.shared.activateFileViewerSelecting([folder]) } else { NSWorkspace.shared.open(folder) }
        case nil: break
        }
    }

    /// Also a link that leads nowhere is there.
    private static func isThere(_ path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0
    }

    /// The menu of a right-click: what the toolbar has, for the rows that were clicked. What doesn't apply isn't in it.
    func menu(for rows: [UnreadableFiles.Row]) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if UnreadableFiles.canShowInFinder(rows) { items.append(DoingMenuItem("Show in Finder") { FilesModel.showInFinder(rows) }) }
        let choices = self.choices(for: rows)
        if !choices.isEmpty {
            let item = NSMenuItem(title: "Exclude", action: nil, keyEquivalent: ""), submenu = NSMenu()
            choices.forEach { choice in submenu.addItem(DoingMenuItem(choice.title) { self.excluding = choice }) }
            item.submenu = submenu
            items.append(item)
        }
        return items
    }
}

/// The files that a backup couldn't read, as a table: each with its folder and why. It stays current while it is open.
struct FilesWindow: View {
    /// The name under which AppKit keeps the window's frame.
    static let frameName = "files"

    @ObservedObject var model: FilesModel
    @ObservedObject var settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let report = model.report {
                // By the minute, or "today" would still stand there tomorrow.
                TimelineView(.everyMinute) { FilesFacts(facts: report.facts(now: $0.date, calendar: .current, locale: .autoupdatingCurrent)) }
                Divider()
            }
            FileTable(rows: model.report?.rows ?? [], more: model.report?.moreText, label: "Unreadable Files", first: .name, autosaveName: "files",
                      onSelect: { model.select($0) }, menu: { model.menu(for: $0) })
                .overlay { if let text = model.report?.emptyText { Text(text).font(.title3).foregroundStyle(.secondary) } }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.showInFinder() } label: { Label("Show in Finder", systemImage: Symbols.folder) }
                    .disabled(!model.can.showInFinder)
                    .help("Show in Finder")
            }
            // Between a picture and a name: without it the two are one group.
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarItem(placement: .primaryAction) {
                Menu { ExcludeItems(model: model, choices: model.can.exclude) } label: { Label("Exclude", systemImage: Symbols.exclude) }
                    .labelStyle(.titleAndIcon)
                    .disabled(model.can.exclude.isEmpty)
                    .help("Exclude from backups")
            }
        }
        .navigationTitle(model.report?.title ?? "Unreadable Files")
        .navigationSubtitle(model.report?.subtitle ?? "")
        .frame(minWidth: 520, minHeight: 220)
        .background(WindowFrame(name: FilesWindow.frameName, onKey: { model.setFront($0) }))
        .sheet(item: $model.excluding) { choice in
            if let values = model.values, let set = model.set.flatMap(values.settings.set(named:)) {
                LeftOutSheet(model: settings, set: set, values: values, adding: choice.entries)
            }
        }
    }
}

/// What stands above the table, as on a restore's page.
private struct FilesFacts: View {
    let facts: [BackupSidebar.Fact]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(facts) { fact in
                GridRow {
                    Text(fact.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(fact.value).textSelection(.enabled)
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.vertical, 10)
    }
}

/// The choices of "Exclude", in the toolbar and in the File menu.
private struct ExcludeItems: View {
    let model: FilesModel
    let choices: [Exclusion]

    var body: some View {
        ForEach(choices) { choice in Button(choice.title) { model.excluding = choice } }
    }
}

/// The toolbar's commands in the File menu, for the keyboard and for whoever hides the toolbar. They are grey while another window is in
/// front. `can` comes from the app's own model: a menu is drawn anew only when that changes.
struct FilesCommands: SwiftUI.Commands {
    let model: FilesModel
    let can: FilesModel.Can

    var body: some SwiftUI.Commands {
        CommandGroup(after: .saveItem) {
            Button("Show in Finder") { model.showInFinder() }
                .disabled(!can.showInFinder)
            // A submenu can always be opened, also when nothing in it can be chosen.
            Menu("Exclude") {
                if can.exclude.isEmpty { Button("Selected Files…") {}.disabled(true) } else { ExcludeItems(model: model, choices: can.exclude) }
            }
        }
    }
}

extension UnreadableFiles.Row: FileRow {
    func text(in column: UnreadableFiles.Column) -> String {
        switch column {
        case .name: return name
        case .folder: return folder
        case .reason: return reason
        }
    }

    static func look(of column: UnreadableFiles.Column) -> FileColumn {
        switch column {
        case .name: return FileColumn(title: column.title, width: 210)
        case .folder: return FileColumn(title: column.title, width: 220)
        case .reason: return FileColumn(title: column.title, width: 222, truncates: .byTruncatingTail)
        }
    }

    static func sorted(_ rows: [UnreadableFiles.Row], by column: UnreadableFiles.Column, ascending: Bool) -> [UnreadableFiles.Row] {
        UnreadableFiles.sorted(rows, by: UnreadableFiles.Sort(column: column, ascending: ascending))
    }
}
