import Foundation
@testable import ResticBarCore

/// In the place of the app's file of this name. What resticbar-helper does for the app is done in this process, by the
/// same code of the core, over the made-up Mac and with the real restic.
enum HelperProgram {
    struct Answer {
        var end: ChildProcess.End
        var lines: [String] = []
        var said: [String] = []

        var output: Data { Data(lines.map { $0 + "\n" }.joined().utf8) }
        var words: String { said.last { !$0.isEmpty } ?? "resticbar-helper ended with \(end)" }
    }

    static func run(_ arguments: [String], input: String? = nil, keepsLines: Bool = true, onStart: (@escaping () -> Void) -> Void = { _ in },
                    onLine: @escaping (String) -> Void = { _ in }) -> Answer {
        let mac = MadeUpMac.shared, json = Data((input ?? "").utf8)
        var answer = Answer(end: .exit(0))
        // Several restics can have something to say at once.
        let lock = NSLock()
        func say(_ line: String) {
            if keepsLines { lock.withLock { answer.lines.append(line) } }
            onLine(line)
        }
        func complain(_ line: String) { lock.withLock { answer.said.append(line) } }

        let code: Int32
        switch (arguments.first, arguments.dropFirst().first) {
        case ("snapshots", _):
            answer.end = snapshots(mac, onStart: onStart, say: say, complain: complain)
            return answer
        case ("list", _), ("search", _), ("fetch", _), ("restore", _):
            let cancellation = Cancellation()
            onStart { cancellation.cancel() }
            let lines = LineWriter(sink: { data in
                say(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
                return true
            })
            code = Commands.backup(arguments: arguments, input: { json }, locations: mac.locations, secrets: mac.keychain, lines: lines,
                                   cancellation: cancellation, complain: complain) ?? Outcome.exitUsage
        case ("settings", "change"):
            if let why = refusal(ofChange: json, mac) {
                say(why)
                code = Outcome.exitBadSettings
            } else {
                code = Changing.change(json: json, locations: mac.locations, jobs: mac.jobs, say: say)
            }
        case ("repository", "set"):
            if let why = Refusal.why(address: (try? JSONDecoder().decode(Changing.NewRepository.self, from: json))?.address) {
                say(why)
                code = 1
            } else {
                let trial = Changing.Trial()
                onStart { trial.stop() }
                code = Changing.setRepository(json: json, locations: mac.locations, secrets: mac.keychain, trial: trial, say: say)
            }
        case ("secrets", "set"): code = Changing.setSecrets(json: json, locations: mac.locations, secrets: mac.keychain, say: say)
        case ("secrets", "status"): code = Changing.secretsStatus(secrets: mac.keychain, say: say)
        case ("secrets", "show"): code = Changing.showSecrets(secrets: mac.keychain, toTheApp: true, say: say)
        case ("sizes", _): code = sizes(json, mac, say: say)
        case ("checks", _): code = Commands.checks(locations: mac.locations, secrets: mac.keychain, web: NoNetwork(), say: say)
        case ("silence", _): code = Commands.silence(locations: mac.locations, secrets: mac.keychain, web: NoNetwork(), say: say)
        default:
            // The app calls something that this file doesn't know yet.
            complain("the test copy has no stand-in for “\(arguments.joined(separator: " "))”")
            Run.note("!! no stand-in for \(arguments)")
            code = Outcome.exitUsage
        }
        answer.end = .exit(code)
        return answer
    }

    /// As `Commands.snapshots`, which hands restic's words to the program's own stderr: the window says them.
    private static func snapshots(_ mac: MadeUpMac, onStart: (@escaping () -> Void) -> Void, say: (String) -> Void, complain: @escaping (String) -> Void) -> ChildProcess.End {
        guard case .ok(let settings) = SettingsReader.read(locations: mac.locations) else { return .exit(Outcome.exitBadSettings) }
        switch RepositoryAccess.read(from: mac.keychain) {
        case .failure(let missing):
            complain(missing.message)
            return .exit(Outcome.exitKeychain)
        case .success(let access):
            var output = Data()
            let began = Date()
            let child = ChildProcess(command: .snapshots(settings: settings, latestOnly: false), access: access)
            onStart { child.interrupt() }
            let end = child.run(onStdout: { output.append(Data(($0 + "\n").utf8)) }, onStderr: complain)
            Snapshots.record(output: end == .exit(0) ? output : nil, settings: settings, store: mac.store, began: began, now: Date())
            if end == .exit(0) { say(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)) }
            return end
        }
    }

    private static func refusal(ofChange json: Data, _ mac: MadeUpMac) -> String? {
        switch try? JSONDecoder().decode(SettingsChange.self, from: json) {
        case .folders(_, let folders), .add(_, let folders, _): return Refusal.why(folders: folders, locations: mac.locations)
        default: return nil
        }
    }

    /// An entry outside the made-up home isn't measured: on the made-up Mac it isn't there.
    private static func sizes(_ json: Data, _ mac: MadeUpMac, say: @escaping (String) -> Void) -> Int32 {
        let entries = (try? JSONDecoder().decode([String].self, from: json)) ?? []
        let outside = entries.filter { ($0.hasPrefix("/") || $0.hasPrefix("~")) && !Refusal.isInside(mac.locations.expand($0), mac.locations.home.path) }
        for entry in outside {
            if let line = try? JSONEncoder().encode(EntrySize(entry: entry, kind: .missing)) { say(String(decoding: line, as: UTF8.self)) }
        }
        let inside = (try? JSONEncoder().encode(entries.filter { !outside.contains($0) })) ?? Data()
        return Sizes.measure(json: inside, home: mac.locations.home.path, say: say)
    }
}
