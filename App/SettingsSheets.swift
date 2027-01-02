import ResticBarCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - folders

/// A list of folders with + and −. The folders are full paths.
struct FolderList: View {
    @Binding var folders: [String]
    @State private var selection: Set<String> = []
    @State private var picks = false

    var body: some View {
        VStack(spacing: 8) {
            ScrollViewReader { scroller in
                List(folders, id: \.self, selection: $selection) { Text(folderName($0)).truncationMode(.middle).help($0) }
                    .listStyle(.bordered)
                    .asHighAsItsRowsInASheet(folders.count)
                    .accessibilityLabel("Folders")
                    .dropDestination(for: URL.self) { urls, _ in add(urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }) }
                    .onChange(of: folders) { old, new in if new.count > old.count, let last = new.last { scroller.scrollTo(last) } }
            }
            ListButtons(canRemove: !selection.isEmpty, removeWhat: "Remove the folder", remove: {
                folders.removeAll(where: selection.contains)
                selection = []
            }) {
                Button { picks = true } label: { PlusLabel() }.accessibilityLabel("Add a folder").help("Add a folder")
            }
        }
        .fileImporter(isPresented: $picks, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { add(urls) }
        }
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .fileDialogConfirmationLabel("Add")
    }

    /// Chosen behind the +, or dragged into the list. It says whether any of them is new.
    @discardableResult private func add(_ urls: [URL]) -> Bool {
        let new = urls.map { $0.path }.filter { !folders.contains($0) }
        guard !new.isEmpty else { return false }
        folders += new
        selection = Set(new)
        return true
    }
}

struct FoldersSheet: View {
    @ObservedObject var model: SettingsModel
    let set: SavedSettings.BackupSet
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [String]
    @State private var isSaving = false
    @State private var refused: String?

    init(model: SettingsModel, set: SavedSettings.BackupSet) {
        self.model = model
        self.set = set
        _folders = State(initialValue: set.paths)
    }

    private var change: SettingsChange { .folders(set: set.name, folders: folders) }

    var body: some View {
        let changed = folders != set.paths
        let problem = changed ? model.problem(with: change) : nil
        SettingsSheetFrame(title: "\(set.title) Folders", problem: problem ?? refused, isSaving: isSaving, canSave: changed && problem == nil, cancel: { dismiss() }, save: {
            isSaving = true
            model.save([change]) { why in
                isSaving = false
                refused = why
                if why == nil { dismiss() }
            }
        }) {
            VStack(alignment: .leading, spacing: 12) {
                FolderList(folders: $folders)
                if changed, problem == nil {
                    Text("The next backup will read every file again. Existing backups will not be deleted.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
        }
        .onChange(of: folders) { refused = nil }
    }
}

// MARK: - the schedule

/// The fields for a schedule. A schedule that they can't say stays until something is picked.
struct ScheduleFields: View {
    @Binding var choice: ScheduleChoice

    /// The times are the clock's own, on a day without a change to daylight-saving time.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private var step: Binding<Int> {
        Binding(get: { choice.step ?? 0 }, set: { new in
            guard new > 0 else { return }
            let start = choice.start ?? (12, 0)
            choice = ScheduleChoice(step: new, hour: start.hour, minute: start.minute)
        })
    }

    private var minute: Binding<Int> {
        Binding(get: { choice.start?.minute ?? 0 }, set: { choice = .hourly(minute: $0) })
    }

    private var time: Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: TimeInterval((choice.start?.hour ?? 0) * 3600 + (choice.start?.minute ?? 0) * 60)) }, set: { date in
            let parts = ScheduleFields.calendar.dateComponents([.hour, .minute], from: date)
            choice = ScheduleChoice(step: choice.step ?? 24, hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        })
    }

    var body: some View {
        Picker("Back up", selection: step) {
            if choice.step == nil {
                Text(choice == .none ? "Manually" : "Custom").tag(0)
                Divider()
            }
            ForEach(ScheduleChoice.allSteps, id: \.self) { Text(ScheduleChoice.title(ofStep: $0)).tag($0) }
        }
        switch choice.step {
        case nil: EmptyView()
        case 1:
            MinuteField(minute: minute)
        default:
            DatePicker(choice.step == 24 ? "At" : "Starting at", selection: time, displayedComponents: .hourAndMinute)
                .environment(\.calendar, ScheduleFields.calendar)
                .environment(\.timeZone, ScheduleFields.calendar.timeZone)
        }
    }
}

/// The minute, typed or stepped. It counts with every key: a click on "Save" doesn't leave the field.
private struct MinuteField: View {
    @Binding var minute: Int
    @State private var text: String

    init(minute: Binding<Int>) {
        _minute = minute
        _text = State(initialValue: String(minute.wrappedValue))
    }

    var body: some View {
        LabeledContent("Minutes past the hour") {
            TextField("Minutes past the hour", text: $text, prompt: Text("0")).labelsHidden().multilineTextAlignment(.trailing).frame(width: 44)
            Stepper("Minutes past the hour", value: $minute, in: 0...59).labelsHidden()
        }
        .onChange(of: text) {
            let clean = ScheduleChoice.minute(typed: text)
            if clean != text { text = clean }
            if Int(clean) ?? 0 != minute { minute = Int(clean) ?? 0 }
        }
        .onChange(of: minute) { if Int(text) ?? 0 != minute { text = String(minute) } }
    }
}

struct ScheduleSheet: View {
    @ObservedObject var model: SettingsModel
    let set: SavedSettings.BackupSet
    @Environment(\.dismiss) private var dismiss
    @State private var choice: ScheduleChoice
    @State private var isSaving = false
    @State private var refused: String?

    init(model: SettingsModel, set: SavedSettings.BackupSet) {
        self.model = model
        self.set = set
        _choice = State(initialValue: ScheduleChoice(set.schedule))
    }

    var body: some View {
        SettingsSheetFrame(title: "\(set.title) Schedule", problem: refused, isSaving: isSaving,
                           canSave: choice.entries != nil && choice != ScheduleChoice(set.schedule), cancel: { dismiss() }, save: {
            guard let entries = choice.entries else { return }
            isSaving = true
            model.save([.schedule(set: set.name, entries: entries)]) { why in
                isSaving = false
                refused = why
                if why == nil { dismiss() }
            }
        }) {
            Form { ScheduleFields(choice: $choice) }.paneForm()
        }
        .onChange(of: choice) { refused = nil }
    }
}

// MARK: - a new backup

struct NewBackupSheet: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var folders: [String] = []
    @State private var choice = ScheduleChoice.daily(hour: 12, minute: 0)
    @State private var isSaving = false
    @State private var refused: String?

    private var change: SettingsChange { .add(title: title, folders: folders, entries: choice.entries ?? []) }

    var body: some View {
        let complete = !title.trimmingCharacters(in: .whitespaces).isEmpty && !folders.isEmpty
        let problem = complete ? model.problem(with: change) : nil
        SettingsSheetFrame(title: "New Backup", problem: problem ?? refused, isSaving: isSaving, canSave: complete && problem == nil, saveTitle: "Add", cancel: { dismiss() }, save: {
            isSaving = true
            let before = Set(model.values?.settings.sets.map { $0.name } ?? [])
            model.save([change]) { why in
                isSaving = false
                refused = why
                guard why == nil else { return }
                if let new = model.values?.settings.sets.first(where: { !before.contains($0.name) }) { model.selected = new.name }
                dismiss()
            }
        }) {
            Form {
                TextField("Name", text: $title, prompt: Text("Documents"))
                ScheduleFields(choice: $choice)
                VStack(alignment: .leading) {
                    Text("Folders")
                    FolderList(folders: $folders)
                }
            }
            .paneForm()
        }
        .onChange(of: change) { refused = nil }
    }
}

// MARK: - what is excluded

/// It opens from the pane "Backups", and with new entries from the window with the files that couldn't be read.
struct LeftOutSheet: View {
    @ObservedObject var model: SettingsModel
    let set: SavedSettings.BackupSet
    @Environment(\.dismiss) private var dismiss
    @StateObject private var sizes = SizeReader()
    @State private var draft: LeftOutDraft
    @State private var isSaving = false
    @State private var refused: String?

    /// `adding` are new entries for the set's own list, in restic's form.
    init(model: SettingsModel, set: SavedSettings.BackupSet, values: SettingsValues, adding: [String] = []) {
        self.model = model
        self.set = set
        _draft = State(initialValue: LeftOutDraft(set: set.name, values: values, home: model.home, ownList: Surroundings.locations.listFile(forSet: set.name).path, adding: adding))
    }

    var body: some View {
        let problems = draft.problems
        SettingsSheetFrame(title: "Excluded from \(set.title)", width: 680, problem: refused, isSaving: isSaving, canSave: problems.isEmpty && !draft.changes.isEmpty, cancel: { dismiss() }, save: save) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(draft.lists) { list in
                    ExcludedList(title: draft.heading(of: list), list: list, folder: set.paths.first, problems: problems,
                                 draft: $draft, refused: $refused, sizes: sizes, selection: draft.added.intersection(draft.rows(in: list).map { $0.id }))
                }
                if let below { Text(below).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(20)
        }
        .onAppear { sizes.measure(draft.rows.map(draft.line)) }
        .onDisappear { sizes.close() }
        .onChange(of: draft) { refused = nil }
    }

    /// What comes of the changes: how much more the next backup gets.
    private var below: String? {
        let gone = draft.takenOff
        guard !gone.isEmpty else { return nil }
        let known = gone.compactMap(sizes.size)
        return known.isEmpty && gone.contains(where: sizes.isWaiting) ? "Calculating size…"
            : EntrySize.afterRemoval(known, waiting: known.count < gone.count)
    }

    private func save() {
        isSaving = true
        model.save(draft.changes) { why in
            isSaving = false
            refused = why
            if why == nil { dismiss() }
        }
    }
}

/// One list of the sheet, with its own + and −.
private struct ExcludedList: View {
    let title: String
    let list: SettingsValues.List
    /// Where choosing a file starts.
    let folder: String?
    let problems: [Int: String]
    @Binding var draft: LeftOutDraft
    @Binding var refused: String?
    @ObservedObject var sizes: SizeReader
    /// At first the entries that the sheet was opened with.
    @State var selection: Set<Int>
    @State private var picks = false
    @FocusState private var edited: Int?
    /// A new entry whose field isn't there yet.
    @State private var new: Int?
    @State private var sorting = [KeyPathComparator(\Shown.row.text)]
    /// The rows as they were sorted last.
    @State private var sorted: [Int] = []

    /// A row as the table wants it.
    private struct Shown: Identifiable {
        let row: LeftOutDraft.Row
        let used: Int
        var id: Int { row.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.bold()).foregroundStyle(.secondary)
            ScrollViewReader { scroller in
                Table(shown, selection: $selection, sortOrder: $sorting) {
                    TableColumn("Item", value: \.row.text) { entry($0.row) }
                        .width(min: 200, ideal: 440)
                    // The biggest first at the first click.
                    TableColumn("Size", sortUsing: KeyPathComparator(\Shown.used, order: .reverse)) { size(of: $0.row) }
                        .width(min: 90, ideal: 180, max: 260)
                        .alignment(.trailing)
                }
                .tableStyle(.bordered)
                .alternatingRowBackgrounds(.disabled)
                .asHighAsItsRowsInASheet(rows.count, withAProblem: rows.filter { problem(of: $0) != nil }.count, headings: true)
                .accessibilityLabel(title)
                .onDeleteCommand { remove() }
                .dropDestination(for: URL.self) { urls, _ in
                    for url in urls where url.isFileURL { choose(url.path) }
                    return urls.contains { $0.isFileURL }
                }
                .onChange(of: selection) { _, new in if new.count == 1, let id = new.first { scroller.scrollTo(id) } }
                .onChange(of: sorting, initial: true) {
                    edited = nil
                    sort()
                    show(sorted.first(where: selection.contains) ?? sorted.first, in: scroller)
                }
                .onChange(of: sizes.sizes) { if order.column == .size, edited == nil { sort() } }
                .onChange(of: edited) { old, new in
                    // What was typed is an entry now.
                    if old != nil { sizes.measure(draft.rows.filter { problems[$0.id] == nil }.map(draft.line)) }
                    // Not while something is typed: the row would jump away.
                    if new == nil {
                        sort()
                        if selection.count == 1 { show(selection.first, in: scroller) }
                    }
                }
            }
            ListButtons(canRemove: !selection.isEmpty, removeWhat: "Remove the item from \(title)", remove: remove) {
                Menu {
                    Button("Choose File or Folder…") { picks = true }
                    Button("New Pattern") {
                        let id = draft.add("", to: list)
                        new = id
                        selection = [id]
                    }
                } label: { PlusLabel() }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Add an item to \(title)")
                .help("Add an item to \(title)")
            }
        }
        .fileImporter(isPresented: $picks, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls { choose(url.path) }
        }
        .fileDialogDefaultDirectory(folder.map { URL(fileURLWithPath: $0) })
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .fileDialogConfirmationLabel("Add")
    }

    private var rows: [LeftOutDraft.Row] { draft.rows(in: list) }

    /// Not while a new entry is still empty.
    private func problem(of row: LeftOutDraft.Row) -> String? { row.text.isEmpty && edited == row.id ? nil : problems[row.id] }

    private var shown: [Shown] { draft.rows(in: list, by: sorted).map { Shown(row: $0, used: sizes.size(of: draft.line(of: $0))?.used ?? 0) } }

    /// What the headings say. The table's own comparators only tell which one was clicked.
    private var order: EntryOrder {
        guard let first = sorting.first else { return EntryOrder() }
        return EntryOrder(column: first.keyPath == \Shown.used ? .size : .entry, isAscending: first.order == .forward)
    }

    private func sort() { sorted = order.sorted(rows) { sizes.size(of: draft.line(of: $0)) } }

    /// Once the rows are in their new places.
    private func show(_ row: Int?, in scroller: ScrollViewProxy) {
        DispatchQueue.main.async { if let row { scroller.scrollTo(row) } }
    }

    private func entry(_ row: LeftOutDraft.Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Item", text: Binding(get: { row.text }, set: { draft.change(row.id, to: $0) }), prompt: Text("~/Folder, or a name like *.tmp"))
                .labelsHidden()
                .focused($edited, equals: row.id)
                // Both ends of a long path say something, and the pointer over it shows the whole.
                .truncationMode(.middle)
                .help(row.text)
            if let problem = problem(of: row) { Problem(text: problem).font(.callout).lineLimit(1).help(problem) }
        }
        .onAppear {
            guard new == row.id else { return }
            new = nil
            DispatchQueue.main.async { edited = row.id }
        }
    }

    @ViewBuilder private func size(of row: LeftOutDraft.Row) -> some View {
        let line = draft.line(of: row)
        if let size = sizes.size(of: line) {
            Text(size.words).foregroundStyle(.secondary).monospacedDigit()
        } else if sizes.isWaiting(for: line) {
            ProgressView().controlSize(.mini).accessibilityLabel("Calculating size")
        }
    }

    private func choose(_ path: String) {
        let added = draft.add(chosen: path, to: list)
        // After the draft's change, which takes an old reason away.
        DispatchQueue.main.async { refused = added.problem ?? refused }
        guard let id = added.row, let row = draft.rows.first(where: { $0.id == id }) else { return }
        selection = [id]
        sizes.measure([draft.line(of: row)])
    }

    private func remove() {
        draft.remove(selection)
        selection = []
    }
}

// MARK: - what was skipped

/// Apple's own files that the set's last run couldn't read. Nobody can change that: it is only to look at.
struct SkippedSheet: View {
    /// As it is now. nil: a run without such files has ended since.
    let now: MenuState.FilesLine?
    @Environment(\.dismiss) private var dismiss
    /// What the sheet shows, which stays when there is nothing new to show.
    @State private var line: MenuState.FilesLine?
    @State private var selected: [UnreadableFiles.Row] = []

    init(now: MenuState.FilesLine?) {
        self.now = now
        _line = State(initialValue: now)
    }

    var body: some View {
        let rows = UnreadableFiles.rows(line?.files.items ?? [], home: Surroundings.locations.home.path), more = UnreadableFiles.moreText(line?.files.count ?? 0, rows: rows.count)
        VStack(alignment: .leading, spacing: 12) {
            Text(line?.title ?? "").font(.headline)
            FileTable(rows: rows, more: more, label: line?.title ?? "", first: .name, autosaveName: "skipped-files", hasBorder: true, onSelect: { selected = $0 }, menu: menu)
                .frame(height: 260)
            HStack {
                Button("Show in Finder") { FilesModel.showInFinder(selected) }.disabled(!UnreadableFiles.canShowInFinder(selected))
                Spacer()
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        // Wide enough for the longest reason, beside a scroll bar too.
        .frame(width: 720)
        .onChange(of: now) { if let now { line = now } }
    }

    private func menu(for rows: [UnreadableFiles.Row]) -> [NSMenuItem] {
        UnreadableFiles.canShowInFinder(rows) ? [DoingMenuItem("Show in Finder") { FilesModel.showInFinder(rows) }] : []
    }
}
