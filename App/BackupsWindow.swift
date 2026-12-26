import ResticBarCore
import SwiftUI

/// The list of the backups the repository has. The helper asks restic; this window only shows the answer.
struct BackupsWindow: View {
    @State private var rows: [BackupRow] = []
    @State private var loading = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Table(rows) {
                TableColumn("Time") { Text(TimeText.stamp($0.time, zone: .current)) }
                TableColumn("Backup") { Text($0.backup) }
                TableColumn("Files") { Text($0.files.map(String.init) ?? "") }
                TableColumn("Size") { Text($0.size.map(TimeText.size) ?? "") }
                TableColumn("Added") { Text($0.added.map(TimeText.size) ?? "") }
                TableColumn("ID") { Text($0.shortId).font(.system(.body, design: .monospaced)) }
            }
            HStack(spacing: 8) {
                if loading {
                    ProgressView().controlSize(.small)
                    Text("Asking the repository…").foregroundStyle(.secondary)
                } else if let problem {
                    Image(systemName: Symbols.warning).foregroundStyle(.orange)
                    Text(problem).textSelection(.enabled)
                } else {
                    Text(rows.count == 1 ? "1 backup" : "\(rows.count) backups").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Read Again") { load() }.disabled(loading)
            }
        }
        .padding()
        .frame(minWidth: 680, minHeight: 360)
        .onAppear { load() }
    }

    private func load() {
        guard !loading else { return }
        loading = true
        problem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = BackupsWindow.ask()
            DispatchQueue.main.async {
                loading = false
                switch result {
                case .success(let read): rows = read
                case .failure(let failed): problem = failed.text
                }
            }
        }
    }

    struct Failed: Error {
        let text: String
    }

    /// Starts `resticbar-helper snapshots`, which is in the app's own bundle, and reads restic's list from it.
    private nonisolated static func ask() -> Result<[BackupRow], Failed> {
        guard case .ok(let settings) = SettingsReader.read(locations: Locations()) else {
            return .failure(Failed(text: MenuState.settingsText))
        }
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "resticbar-helper") else {
            return .failure(Failed(text: "resticbar-helper isn't in the app's bundle"))
        }
        var output = Data()
        var said: [String] = []
        let end = ChildProcess(executable: helper.path, arguments: ["snapshots"])
            .run(onStdout: { output.append(Data(($0 + "\n").utf8)) }, onStderr: { said.append(ResticOutput.readable(line: $0)) })
        switch end {
        case .exit(0):
            guard let snapshots = try? Snapshots.parse(output) else {
                return .failure(Failed(text: "restic's list couldn't be read"))
            }
            return .success(BackupList.rows(snapshots: snapshots, settings: settings))
        case .exit(11):
            return .failure(Failed(text: "The repository is locked right now. Try again in a while."))
        case .exit(let code):
            return .failure(Failed(text: said.last { !$0.isEmpty } ?? "resticbar-helper ended with exit code \(code)"))
        case .signal(let signal):
            return .failure(Failed(text: "resticbar-helper was ended by signal \(signal)"))
        case .notStarted(let why):
            return .failure(Failed(text: "resticbar-helper could not be started: \(why)"))
        }
    }
}
