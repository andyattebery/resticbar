import Foundation

/// The helper's commands other than `run` and `jobs`. Each returns what the helper exits with.
public enum Commands {
    public static let usage = """
        resticbar-helper run <set>            one backup of one set; this is what launchd starts
        resticbar-helper restic <arguments…>  restic with the repository and the password from the settings
        resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
        resticbar-helper jobs write           writes one launchd job file for each set, from the settings
        resticbar-helper jobs load            loads the job files into launchd
        resticbar-helper jobs unload          unloads them
        resticbar-helper jobs status          for each job: its file, whether it is loaded, and what macOS says
        resticbar-helper check-settings       says what is wrong with the settings file
        resticbar-helper version
        """

    public static func version() -> String {
        "resticbar-helper \(ResticBarVersion.current)"
    }

    /// Prints what is wrong with the settings, or that nothing is.
    public static func checkSettings(locations: Locations, say: (String) -> Void) -> Int32 {
        switch SettingsReader.read(locations: locations) {
        case .ok:
            say("settings: ok")
            return 0
        case .wrong(let problems):
            problems.forEach(say)
            return Outcome.exitBadSettings
        }
    }

    /// Any restic command with the app's repository and password, with the terminal's own input and output.
    public static func restic(arguments: [String], locations: Locations, say: (String) -> Void) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        let child = ChildProcess(command: .passthrough(settings: settings, arguments: arguments))
        return code(child.runInherited(), say: say)
    }

    /// Prints every backup the repository has under the settings' host name, as restic's JSON,
    /// and refreshes repository.json from it.
    public static func snapshots(locations: Locations, clock: () -> Date = Date.init, say: (String) -> Void) -> Int32 {
        guard let settings = settings(locations: locations, say: say) else { return Outcome.exitBadSettings }
        let store = StateStore(folder: locations.stateFolder)
        try? store.makeFolder()
        var output = Data()
        let began = clock()
        let child = ChildProcess(command: .snapshots(settings: settings, latestOnly: false))
        let end = child.run(onStdout: { output.append(Data(($0 + "\n").utf8)) },
                            onStderr: { FileHandle.standardError.write(Data(($0 + "\n").utf8)) })
        Snapshots.record(output: end == .exit(0) ? output : nil, settings: settings, store: store, began: began, now: clock())
        if end == .exit(0) {
            say(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines))
        }
        return code(end, say: say)
    }

    private static func settings(locations: Locations, say: (String) -> Void) -> Settings? {
        switch SettingsReader.read(locations: locations) {
        case .ok(let settings):
            return settings
        case .wrong(let problems):
            problems.forEach(say)
            return nil
        }
    }

    private static func code(_ end: ChildProcess.End, say: (String) -> Void) -> Int32 {
        switch end {
        case .exit(let code):
            return code
        case .signal(let signal):
            say("restic was ended by signal \(signal)")
            return 1
        case .notStarted(let why):
            say("restic could not be started: \(why)")
            return 1
        }
    }
}
