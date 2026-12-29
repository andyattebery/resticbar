import Foundation
import ResticBarCore

// resticbar-helper: the background program. launchd starts `run <set>`; the rest is for an installer
// and for a terminal. Everything it does is in ResticBarCore.

setvbuf(stdout, nil, _IOLBF, 0)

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

let arguments = Array(CommandLine.arguments.dropFirst())
let locations = Locations()

switch arguments.first {
case "run":
    guard arguments.count == 2, Settings.isValidSetName(arguments[1]) else { wrongCall() }
    let run = BackupRun(setName: arguments[1], environment: RunEnvironment(locations: locations))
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
    exit(Commands.restic(arguments: Array(arguments.dropFirst()), locations: locations, say: say))

case "snapshots":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.snapshots(locations: locations, say: say))

case "check-settings":
    guard arguments.count == 1 else { wrongCall() }
    exit(Commands.checkSettings(locations: locations, say: say))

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
