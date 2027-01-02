import ResticBarCore
import ServiceManagement
import SwiftUI

struct GeneralPane: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    let values: SettingsValues

    private var settings: SavedSettings { values.settings }

    var body: some View {
        Form {
            Section("Startup") {
                SavedToggle(title: "Open at Login", isOn: settings.openAtLogin) { on, done in
                    model.change(.openAtLogin(on), at: .openAtLogin) { _ in done() }
                } below: {
                    Refused(model.refused[.openAtLogin])
                }
                if status.loginSwitchedOff {
                    LabeledContent("Turned off in System Settings") {
                        Button("Open System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }
            Section("Pause") {
                PauseLengths(model: model, saved: settings.pauseChoicesDays)
                PauseScriptRow(model: model, path: settings.pauseScript)
            }
            RepositorySection(status: status, model: model)
            Section("restic") {
                SettingRow("Wait for locked repository") {
                    SavedPicker(title: "Wait for locked repository", value: settings.repository.lockWaitMinutes, choices: [1, 2, 4, 6, 12, 24].map { $0 * 60 },
                                words: { SettingsEditor.wait($0).capitalized }) { minutes, done in
                        model.change(.lockWait(minutes: minutes), at: .lockWait) { _ in done() }
                    }
                } below: {
                    Refused(model.refused[.lockWait])
                }
                LabeledContent("Path to restic") { Text(settings.restic).textSelection(.enabled) }
            }
        }
        .paneForm()
    }
}

/// The repository's fields. They count together, and restic opens the repository with them before they are saved.
private struct RepositorySection: View {
    @ObservedObject var status: StatusModel
    @ObservedObject var model: SettingsModel
    @FocusState private var isInAddress: Bool

    var body: some View {
        Section("restic Repository") {
            if let draft = model.repository {
                // Not SwiftUI's own way to unwrap a binding: that one ends the app when the draft goes, as it does when the window closes.
                Group { fields(Binding(get: { model.repository ?? draft }, set: { if model.repository != nil { model.repository = $0 } })) }
                    .disabled(status.menu.isBusy || model.isTryingTheRepository)
                    .onSubmit(model.saveTheRepository)
                buttons(draft)
            } else {
                HStack { Spacer(); ProgressView().controlSize(.small).accessibilityLabel("Reading the keychain"); Spacer() }
            }
            if status.menu.isBusy { BusyRow() }
        }
        .onChange(of: model.repository) { if !model.isTryingTheRepository { model.forgetTheRepositorysAnswer() } }
    }

    @ViewBuilder private func fields(_ draft: Binding<RepositoryDraft>) -> some View {
        SettingRow("Address") {
            Input(title: "Address", text: draft.address.address, prompt: draft.wrappedValue.knowsAddress ? "rest:https://backup.example.com/" : keep, isLong: true)
                .focused($isInAddress)
                .onChange(of: isInAddress) { _, isIn in if !isIn { draft.wrappedValue.address.split() } }
        } below: {
            KeychainTrouble(model: model, secret: .repository, name: "address")
        }
        if draft.wrappedValue.address.takesLogin {
            LabeledContent("User name") { Input(title: "User name", text: draft.address.user) }
            LabeledContent("Server password") { Input(title: "Server password", text: draft.address.password, secret: "the server password") }
        }
        SettingRow("Repository password") {
            Input(title: "Repository password", text: draft.password, prompt: draft.wrappedValue.knowsPassword ? "" : keep, secret: "the repository password")
        } below: {
            KeychainTrouble(model: model, secret: .password, name: "password")
        }
        SettingRow("Host name") {
            Input(title: "Host name", text: draft.host)
        } below: {
            if draft.wrappedValue.hostChanged {
                Text("The next backup will read every file again. Earlier backups will no longer be listed in Backups.")
            }
        }
    }

    private func buttons(_ draft: RepositoryDraft) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if model.repositoryIsEmpty {
                Problem(text: "The repository has no backups for host “\(draft.host)”.")
            } else if let problem = model.repositoryProblem {
                Problem(text: problem).textSelection(.enabled)
            }
            Spacer()
            if model.isTryingTheRepository {
                ProgressView().controlSize(.small).accessibilityLabel("Opening the repository")
                Button("Cancel", action: model.stopTryingTheRepository)
            } else {
                Button("Revert", action: model.revertTheRepository).disabled(!draft.isChanged)
            }
            Button(model.repositoryIsEmpty ? "Save Anyway" : "Save", action: model.saveTheRepository)
                .disabled(!draft.isChanged || !draft.isComplete || model.isTryingTheRepository || status.menu.isBusy)
        }
    }

    /// The prompt of an empty field whose saved value can't be shown.
    private var keep: String { "Leave blank to keep current" }
}

/// Why some fields are dimmed.
struct BusyRow: View {
    var body: some View {
        Text("Some settings can’t be changed while a backup is running.").foregroundStyle(.secondary)
    }
}

/// Why the keychain doesn't give a password or a key, or why it isn't shown.
struct KeychainTrouble: View {
    @ObservedObject var model: SettingsModel
    let secret: Secret
    /// "password"
    let name: String

    var body: some View {
        switch model.secrets[secret] {
        case nil: EmptyView()
        case "saved"?: if model.hasAskedForValues, model.secretValues[secret] == nil { Text("The \(name) is saved but can’t be shown.") }
        case "missing"?: Problem(text: "The \(name) can’t be found in the keychain.")
        case let why?: Problem(text: "The \(name) can’t be read: \(why).")
        }
    }
}

/// The lengths that the menu offers. A length counts when its row is left, and a removal at once.
private struct PauseLengths: View {
    @ObservedObject var model: SettingsModel
    let saved: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Durations")
            SavedList(title: "Pause durations", one: "a duration", saved: saved.map(String.init), new: next, checked: checked, save: { days, done in
                model.change(.pauseChoices(days.compactMap { Int($0) }), at: .pauseChoices) { _ in done() }
            }, onSame: { model.refuse(at: .pauseChoices, nil) }) { row in
                HStack(spacing: 6) {
                    TextField("Days", text: row.text).labelsHidden().multilineTextAlignment(.trailing).frame(width: 28)
                    Text(Pause.days(from: row.wrappedValue.text) == 1 ? "day" : "days").foregroundStyle(.secondary)
                    Spacer()
                }
            }
            Refused(model.refused[.pauseChoices]).font(.subheadline)
        }
    }

    /// Sorted, and each once.
    private func checked(_ texts: [String]) -> [String]? {
        let days = texts.compactMap { Pause.days(from: $0) }
        guard days.count == texts.count else {
            model.refuse(at: .pauseChoices, "Enter a whole number from 1 to \(Pause.maxDays).")
            return nil
        }
        model.refuse(at: .pauseChoices, nil)
        return Array(Set(days)).sorted().map(String.init)
    }

    /// A usual length that isn't there yet, the next longer one first.
    private func next(after texts: [String]) -> String {
        let days = texts.compactMap { Int($0) }
        let usual = [1, 2, 3, 5, 7, 14, 30, 60, 90, 180, 365], longest = days.max() ?? 0
        return (usual.first { $0 > longest } ?? usual.first { !days.contains($0) }).map(String.init) ?? ""
    }
}

/// The program that is run when a pause starts and when it ends, and behind the "i" its usage.
private struct PauseScriptRow: View {
    @ObservedObject var model: SettingsModel
    let path: String?
    @State private var picks = false
    @State private var showsCalls = false

    private static let what = "Run this script when a pause starts and ends"

    var body: some View {
        SettingRow("Script") {
            HStack {
                // Cut in the middle when it is too long: a row whose value doesn't fit puts each of its buttons on a line of its own.
                let shown = path.map(Surroundings.locations.shorten)
                Text(shown ?? "None")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(shown ?? PauseScriptRow.what)
                    .frame(maxWidth: 320, alignment: .trailing)
                Button("Choose…") { picks = true }.accessibilityLabel("Choose the pause script")
                if path != nil {
                    Button("Remove") { model.change(.pauseScript(nil), at: .pauseScript) }.accessibilityLabel("Remove the pause script")
                }
                Button { showsCalls = true } label: { Image(systemName: Symbols.information) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Show the script’s arguments")
                    .help("Show the script’s arguments")
                    .popover(isPresented: $showsCalls, arrowEdge: .bottom) { ScriptUsage() }
            }
        } below: {
            Refused(model.refused[.pauseScript])
        }
        .help(PauseScriptRow.what)
        .disabled(model.saving.contains(.pauseScript))
        .fileImporter(isPresented: $picks, allowedContentTypes: [.item]) { result in
            guard case .success(let file) = result else { return }
            model.change(typed: .pauseScript(file.path), at: .pauseScript) { _ in }
        }
        .fileDialogDefaultDirectory(path.map { URL(fileURLWithPath: $0).deletingLastPathComponent() } ?? Surroundings.locations.home)
        .fileDialogBrowserOptions(.includeHiddenFiles)
        .fileDialogConfirmationLabel("Choose")
    }
}

/// What the script is called with. One text, so that all of it can be selected at once.
struct ScriptUsage: View {
    var body: some View {
        Text(PauseScript.usage)
            .monospaced()
            .textSelection(.enabled)
            .padding()
    }
}
