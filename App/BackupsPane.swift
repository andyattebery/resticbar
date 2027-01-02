import ResticBarCore
import SwiftUI

/// The sets: a list, and beside it what the selected one goes by.
struct BackupsPane: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    let values: SettingsValues
    @State private var sheet: SetSheet?
    @State private var removes = false

    /// A sheet with the name of the set it is about. It stays with that set, whatever is selected behind it meanwhile.
    private enum SetSheet: Hashable, Identifiable {
        case folders(String), schedule(String), leftOut(String), skipped(String), new
        var id: SetSheet { self }

        var set: String? {
            switch self {
            case .folders(let set), .schedule(let set), .leftOut(let set), .skipped(let set): return set
            case .new: return nil
            }
        }
    }

    private var sets: [SavedSettings.BackupSet] { values.settings.sets }
    private var set: SavedSettings.BackupSet? { sets.first { $0.name == model.selected } ?? sets.first }
    private var isBusy: Bool { status.menu.isBusy }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                List(sets, id: \.name, selection: Binding(get: { set?.name }, set: { if let name = $0 { model.selected = name } })) { SetRow(title: $0.title, isSelected: $0.name == set?.name) }
                    .listStyle(.bordered)
                    .accessibilityLabel("Backups")
                ListButtons(canRemove: sets.count > 1 && !isBusy, removeWhat: "Remove \(set?.title ?? "")", remove: { removes = true }) {
                    Button { sheet = .new } label: { PlusLabel() }
                        .disabled(isBusy)
                        .accessibilityLabel("Add a backup")
                        .help("Add a backup")
                }
            }
            .frame(width: 160)
            .padding([.leading, .vertical], 20)
            if let set { form(set).id(set.name).accessibilityElement(children: .contain).accessibilityLabel(set.title) }
        }
        // As high as the form, and the list follows.
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $sheet) { sheet in
            switch (sheet, sets.first { $0.name == sheet.set }) {
            case (.new, _): NewBackupSheet(model: model)
            case (.folders, let set?): FoldersSheet(model: model, set: set)
            case (.schedule, let set?): ScheduleSheet(model: model, set: set)
            case (.leftOut, let set?): LeftOutSheet(model: model, set: set, values: values)
            case (.skipped, let set?): SkippedSheet(now: skipped(in: set.name))
            default: EmptyView()
            }
        }
        // An installer's run can take a set away while its sheet is open.
        .onChange(of: sets.map { $0.name }) { _, names in
            if let name = sheet?.set, !names.contains(name) { sheet = nil }
        }
        .alert("Remove the backup “\(set?.title ?? "")”?", isPresented: $removes, presenting: set) { set in
            Button("Remove") { model.change(.remove(set: set.name), at: .removed(set.name)) }
            Button("Cancel", role: .cancel) {}
        } message: { Text(removalText($0)) }
    }

    private func skipped(in set: String) -> MenuState.FilesLine? { status.menu.applesOwnLines.first { $0.set == set } }

    private func removalText(_ set: SavedSettings.BackupSet) -> String {
        let folders = set.paths.map { $0 == Surroundings.locations.home.path ? "your home folder" : folderName($0) }.formatted(.list(type: .and))
        var text = "\(folders.prefix(1).uppercased() + folders.dropFirst()) will no longer be backed up. Existing backups will not be deleted."
        let others = SettingsEditor.setsThatLeaveOut(set.name, in: values)
        if !others.isEmpty { text += "\n\n\(others.formatted(.list(type: .and))) \(others.count == 1 ? "excludes" : "exclude") this folder, so it won’t be backed up at all." }
        return text
    }

    private func form(_ set: SavedSettings.BackupSet) -> some View {
        Form {
            Section {
                SettingRow("Name") {
                    SavedField(title: "Name", value: set.title, putsBack: true) { text, done in
                        model.change(.title(set: set.name, title: text), at: .title(set.name)) { done($0 == nil) }
                    } onSame: {
                        model.refuse(at: .title(set.name), nil)
                    }
                } below: {
                    Refused(model.refused[.title(set.name)])
                }
                SettingRow(set.paths.count == 1 ? "Folder" : "Folders") {
                    Text(set.paths.map(folderName).joined(separator: "\n")).multilineTextAlignment(.trailing)
                    ChangeButton(what: "Change the folders of \(set.title)") { sheet = .folders(set.name) }.disabled(isBusy)
                }
                SettingRow("Schedule") {
                    Text(ScheduleChoice(set.schedule).words(locale: .autoupdatingCurrent))
                    ChangeButton(what: "Change the schedule of \(set.title)") { sheet = .schedule(set.name) }.disabled(isBusy)
                }
                // Where a click on that line of the menu leads.
                if status.menu.problems.contains(where: { $0.click == .settings(.backup(set.name)) }) {
                    LabeledContent {
                        if model.saving.contains(.schedule(set.name)) { ProgressView().controlSize(.small).accessibilityLabel("Loading") }
                        Button("Try Again") { model.change(.schedule(set: set.name, entries: set.schedule), at: .schedule(set.name)) }
                            .disabled(isBusy || model.saving.contains(.schedule(set.name)))
                    } label: {
                        Problem(text: "Schedule not applied")
                        Refused(model.refused[.schedule(set.name)])
                    }
                }
                SettingRow("Excluded") {
                    let count = values.lists(of: set.name).reduce(0) { $0 + $1.entries.count }
                    Text(count == 0 ? "None" : count == 1 ? "1 item" : "\(count.formatted()) items")
                    ChangeButton(what: "Change what is excluded from \(set.title)") { sheet = .leftOut(set.name) }
                }
                SavedToggle(title: "Skip files not downloaded from iCloud", isOn: set.skipCloudOnlyFiles) { on, done in
                    model.change(.skipCloudOnlyFiles(set: set.name, skip: on), at: .skip(set.name)) { _ in done() }
                } below: {
                    Refused(model.refused[.skip(set.name)])
                }
                SettingRow("Ping URL") {
                    SavedField(title: "Ping URL", value: set.pingURL?.absoluteString ?? "", prompt: "https://example.com/ping", isLong: true) { text, done in
                        model.change(typed: .pingURL(set: set.name, url: text), at: .pingURL(set.name), answer: done)
                    } onSame: {
                        model.refuse(at: .pingURL(set.name), nil)
                    }
                } below: {
                    if let why = model.refused[.pingURL(set.name)] { Problem(text: why) } else if let failed = status.menu.failedPings[set.name] { Problem(text: failed) }
                }
                .help("Ping this URL after each successful backup")
                // What its last run couldn't read and nobody can change: only said here, and only when there is any.
                if let files = skipped(in: set.name) {
                    SettingRow("Skipped") {
                        Text(files.text)
                        ChangeButton(title: "Details…", what: "Show the files skipped in \(set.title)") { sheet = .skipped(set.name) }
                    }
                }
                if let why = model.refused[.removed(set.name)] { Problem(text: "\(set.title) couldn’t be removed. \(why)") }
                if isBusy { BusyRow() }
            }
        }
        .paneForm()
    }
}

/// A set in the list. The selected one says whose settings stand beside the list, so it keeps the accent color while one of them is
/// edited: by itself a list turns it gray then.
private struct SetRow: View {
    let title: String
    let isSelected: Bool
    @Environment(\.controlActiveState) private var window

    var body: some View {
        let isLit = isSelected && window != .inactive
        Text(title)
            .foregroundStyle(isLit ? AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor)) : AnyShapeStyle(.primary))
            .listRowBackground(isLit ? Color(nsColor: .selectedContentBackgroundColor) : nil)
    }
}
