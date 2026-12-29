import Foundation
import ResticBarCore

// resticbar-helper: the background program. launchd starts `run <set>`, and the menu bar item what only this program can do:
// it is the one that reads the keychain. The rest is for an installer and for a terminal. Everything it does is in ResticBarCore.

setvbuf(stdout, nil, _IOLBF, 0)
// A starter that ignores this signal hands that on, and then nobody learns how restic ended.
signal(SIGCHLD, SIG_DFL)

func say(_ text: String) {
    print(text)
}

func wrongCall() -> Never {
    print(Commands.usage)
    exit(Outcome.exitUsage)
}

/// Reads the settings, or says what is wrong with them and ends the helper.
func settingsOrExit(_ locations: Locations) -> Settings {
    switch SettingsReader.read(locations: locations) {
    case .ok(let settings):
        return settings
    case .wrong(let problems):
        problems.forEach(say)
        exit(Outcome.exitBadSettings)
    }
}

/// What an installer or the menu bar item hands over. A keyboard is a wrong call: nobody types it, and a secret would stand on the screen.
func input() -> Data {
    guard isatty(STDIN_FILENO) == 0 else { wrongCall() }
    return FileHandle.standardInput.readDataToEndOfFile()
}

let arguments = Array(CommandLine.arguments.dropFirst())
let locations = Locations()
// From here on macOS asks nobody for the keychain's password on behalf of this process.
let secrets = Keychain()

switch arguments.first {
case "run":
    guard arguments.count == 2, Settings.isValidSetName(arguments[1]) else { wrongCall() }
    let run = BackupRun(setName: arguments[1], environment: RunEnvironment(locations: locations, secrets: secrets))
    // The signals are handled on a queue of their own, since the run itself blocks the main thread.
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let queue = DispatchQueue(label: "signals")
    let onTerminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
    // launchd's way to end a job, as at a restart of the Mac.
    onTerminate.setEventHandler { run.cancel(passOn: true, cutOff: true) }
    onTerminate.resume()
    // "Cancel Backup". In a terminal, Ctrl-C reaches restic by itself, so the helper doesn't send it a second time.
    let onInterrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
    onInterrupt.setEventHandler { run.cancel(passOn: isatty(STDIN_FILENO) == 0) }
    onInterrupt.resume()
    exit(run.run())

case "restic":
    // Ctrl-C is restic's to handle: the helper waits for it.
    signal(SIGINT, SIG_IGN)
    exit(Commands.restic(arguments: Array(arguments.dropFirst()), locations: locations, secrets: secrets, say: say))

case "snapshots":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.snapshots(locations: locations, secrets: secrets, say: say))

case "settings":
    guard arguments.count == 2 else { wrongCall() }
    switch arguments[1] {
    case "check": exit(Installing.checkSettings(json: input(), locations: locations, secrets: secrets, say: say))
    case "write": exit(Installing.writeSettings(json: input(), locations: locations, say: say))
    default: wrongCall()
    }

case "secrets":
    guard arguments == ["secrets", "write"] else { wrongCall() }
    exit(Installing.writeSecrets(json: input(), secrets: secrets, say: say))

case "check-settings":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.checkSettings(locations: locations, secrets: secrets, say: say))

case "checks":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.checks(locations: locations, secrets: secrets, web: SystemWebTransport(), say: say))

case "silence":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.silence(locations: locations, secrets: secrets, web: SystemWebTransport(), say: say))

case "list", "search", "versions", "compare", "fetch", "restore":
    // Whoever reads this may go away: the failed line says so, and restic is stopped cleanly then.
    signal(SIGPIPE, SIG_IGN)
    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)
    let cancellation = Cancellation()
    // On a queue of their own, since the command blocks the main thread. restic minds only the first signal it gets, so it
    // does no harm that Ctrl-C in a terminal has reached it already.
    let stops = [SIGTERM, SIGINT].map { DispatchSource.makeSignalSource(signal: $0, queue: DispatchQueue(label: "signals")) }
    for stop in stops {
        stop.setEventHandler { cancellation.cancel() }
        stop.resume()
    }
    guard let code = Commands.backup(arguments: arguments, input: input, locations: locations, secrets: secrets,
                                     lines: LineWriter(descriptor: STDOUT_FILENO), cancellation: cancellation) else { wrongCall() }
    exit(code)

case "version":
    guard arguments.count == 1 else { wrongCall() }
    say(Commands.version())

case "jobs":
    guard arguments.count == 2 else { wrongCall() }
    let helper = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let jobs = JobFiles(locations: locations, launchctl: SystemLaunchctl(), backgroundItems: SystemBackgroundItems(), helperPath: helper)
    let settings = settingsOrExit(locations)
    switch arguments[1] {
    case "write": jobs.write(settings: settings).forEach(say)
    case "load": jobs.load(settings: settings).forEach(say)
    case "unload": jobs.unload(settings: settings).forEach(say)
    case "status": jobs.status(settings: settings).forEach(say)
    default: wrongCall()
    }

default:
    wrongCall()
}
