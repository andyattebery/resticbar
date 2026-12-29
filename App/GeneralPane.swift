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
                SavedToggle(title: "Open at login", isOn: settings.openAtLogin) { on, done in
                    model.change(.openAtLogin(on), at: .openAtLogin) { _ in done() }
                } below: {
                    Text("Backups start on schedule without it.")
                    Refused(model.refused[.openAtLogin])
                }
                if status.loginSwitchedOff {
                    LabeledContent("Switched off in System Settings.") {
                        Button("Open System Settings…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
            }
            PauseLengths(model: model, saved: settings.pauseChoicesDays)
            RepositorySection(status: status, model: model)
            Section("restic") {
                SettingRow("Wait while the repository is locked") {
                    SavedPicker(title: "Wait while the repository is locked", value: settings.repository.lockWaitMinutes, choices: [1, 2, 4, 6, 12, 24].map { $0 * 60 },
                                words: { SettingsEditor.wait($0).capitalized }) { minutes, done in
                        model.change(.lockWait(minutes: minutes), at: .lockWait) { _ in done() }
                    }
                } below: {
                    Text("A cleanup on the server can lock it for hours.")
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
            Text("The backups are encrypted with it. A new one here doesn't change the repository's own.")
            KeychainTrouble(model: model, secret: .password, name: "password")
        }
        SettingRow("Host name") {
            Input(title: "Host name", text: draft.host)
        } below: {
            Text(draft.wrappedValue.hostChanged
                ? "This starts a history of its own: the next backup reads every file again, and earlier ones leave the list in “Backups…”."
                : "This Mac's backups are stored under this name.")
        }
    }

    private func buttons(_ draft: RepositoryDraft) -> some View {
        HStack(alignment: .firstTextBaseline) {
            if model.repositoryIsEmpty {
                Problem(text: "The repository opens and has no backups under the name \(draft.host).")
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
    private var keep: String { "Leave empty to keep the saved one" }
}

/// Why some fields are dimmed.
struct BusyRow: View {
    var body: some View {
        Text("A backup is running. What it goes by can be changed when it has ended.").foregroundStyle(.secondary)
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
        case "saved"?: if model.hasAskedForValues, model.secretValues[secret] == nil { Text("The \(name) is in the keychain, and can't be shown.") }
        case "missing"?: Problem(text: "The \(name) isn't in the keychain.")
        case let why?: Problem(text: "The \(name) can't be read: \(why).")
        }
    }
}

/// The lengths that the menu offers. A length counts when its row is left, and a removal at once.
private struct PauseLengths: View {
    @ObservedObject var model: SettingsModel
    let saved: [Int]

    var body: some View {
        Section("Pause Lengths") {
            VStack(alignment: .leading, spacing: 6) {
                SavedList(title: "Pause lengths", one: "a length", saved: saved.map(String.init), new: next, checked: checked, save: { days, done in
                    model.change(.pauseChoices(days.compactMap { Int($0) }), at: .pauseChoices) { _ in done() }
                }, onSame: { model.refuse(at: .pauseChoices, nil) }) { row in
                    HStack(spacing: 6) {
                        TextField("Days", text: row.text).labelsHidden().multilineTextAlignment(.trailing).frame(width: 28)
                        Text(Pause.days(from: row.wrappedValue.text) == 1 ? "day" : "days").foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                Group {
                    Text("“Pause For” in the menu offers these.")
                    Refused(model.refused[.pauseChoices])
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// Sorted, and each once.
    private func checked(_ texts: [String]) -> [String]? {
        let days = texts.compactMap { Pause.days(from: $0) }
        guard days.count == texts.count else {
            model.refuse(at: .pauseChoices, "A pause is a whole number of days, from 1 to \(Pause.maxDays).")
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
