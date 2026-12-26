# ResticBar: how the code is built

What the app does is in [SPEC.md](SPEC.md). This document says how.

## Status: the menu bar item is built, without the pause and the server's side

| Part | Built |
|---|---|
| The helper's commands: `run`, `restic`, `snapshots`, `jobs`, `check-settings`, `version` | yes |
| A run: every step but the pause (step 3) | yes |
| The launchd job files, and `jobs status` with what macOS says about each | yes |
| The alerts: whether a result is news, and the messages for the owner | yes, without the Pushover message |
| The menu bar item: status, errors, Back Up Now, Cancel, notifications, the window with the backups, opening at login | yes, without the rows for the pause and the server's side |
| The pause, and the silence in Grafana | no |
| The three web clients: Pushover, Healthchecks, Grafana | no |

A part that isn't built is still described below, as the design it will be built to. "What has been shown to work" lists what has run on a Mac, and "Not run yet" lists what the design assumes without having run it.

## In short

```
launchd ──starts──▶ resticbar-helper run <set> ──starts──▶ restic backup --json
                          │  writes
                          ▼
            ~/Library/Application Support/ResticBar/state/*.json
                          ▲  reads
                          │
     ResticBar (menu bar item) ──launchctl kickstart / kill──▶ launchd
```

- **Two programs in one app bundle.** `ResticBar` is the menu bar item. `resticbar-helper` is the background program, in the same bundle's `Contents/MacOS`.
- **They share files, not a connection.** The helper writes small JSON files about what it does. The menu bar item reads them. Neither needs the other to run.
- **launchd is the only thing that starts a backup.** On the schedule, and when the menu bar item asks it to.
- **One shared library,** `ResticBarCore`, holds everything that can be tested without macOS's permissions: the settings, restic's arguments and output, the state, the alerts, what the menu shows, and later the pause and the three web clients.

## Two programs

A menu bar item can be quit, and a backup must not stop with it. So what runs restic is a program of its own, started by launchd. It is inside the app's bundle because macOS then counts it as the app: Full Disk Access is granted to `ResticBar`, once, and the helper has it.

The helper never replaces itself with restic. It starts restic as a child and waits, so that macOS keeps checking the helper, and restic inherits the access.

## What has been shown to work

On macOS 27.2 with Xcode 27.3, XcodeGen 2.49.1, restic 0.20.0 and a self-signed code-signing certificate.

**Full Disk Access**
- A program in the app's `Contents/MacOS`, started by launchd from a job file in `~/Library/LaunchAgents` that names the app in `AssociatedBundleIdentifiers`, has the app's Full Disk Access. Before the grant it was refused. After the grant was removed it was refused again.
- That holds for a start by the job's schedule (`StartCalendarInterval`) as for a start by `launchctl kickstart`.
- restic started by that program inherits the access.
- The access lasts through a different version of restic, and through a rebuild of the app.
- After a refused run, macOS lists the app by itself under Full Disk Access, switched off, under the app's name. Switching that entry on is the grant.
- `tccutil reset SystemPolicyAllFiles <bundle identifier>` removes the grant.
- After the grant, macOS offers to restart the app, and the grant holds through a rebuild of the app.

**Background activity**
- Each job shows in System Settings' Background App Activity list. Seen under the helper's name, `resticbar-helper`, once for each job, beside an entry for the app itself; for another app the name changed to the app's a while after loading.
- `SMAppService.statusForLegacyPlist(at:)` tells a switched-off job apart: `enabled` while it is allowed, `requiresApproval` once the owner has switched it off. A program inside the app and one outside any app get the same answer.
- It says `enabled` also for a job file in `~/Library/LaunchAgents` that was never loaded, and `notRegistered` for a path that doesn't exist. So only `requiresApproval` means something.
- A switched-off job isn't loaded at all: `launchctl print` doesn't find it, `launchctl kickstart` fails, and its schedule starts nothing.
- Switched on again, macOS loads the job again by itself, and with it every job file of the app in `~/Library/LaunchAgents`, also one that was written and never loaded.
- `SMAppService.mainApp.register()` works for an app signed with a self-signed certificate: the status is `enabled` afterwards, and `unregister()` takes it out again. That the app then opens at a login wasn't watched.
- A notification from an app signed that way appears once the owner has allowed it. While macOS's question is still open, the app's notification settings already read as not allowed.

**launchd**
- launchd starts a job at its calendar minute, a few seconds into it.
- A job file without `ProcessType` lets restic work at full speed. A full backup of 2 GB to a repository on the same disk, the median of three runs: 4.7 s without the key, 4.7 s with `Interactive`, 22.9 s with `Background`. Started from a shell it took 5.7 s. Not measured: `Standard`, which launchd's manual calls the same as leaving the key out, and a repository reached over a network.
- `launchctl kill SIGTERM` reaches the helper. The helper sends restic SIGINT, restic ends with exit code 130, stores no backup and leaves no lock.
- **After the app was replaced while its jobs were loaded, launchd refused the first start of each job.** Its log said `OS_REASON_CODESIGNING | Launch Constraint Violation … (Constraint not matched)`; `launchctl kickstart` still exited 0, the helper never ran, and the next start worked. With the jobs unloaded before the app was replaced and loaded after, the first start worked. Seen once each way; why macOS does it isn't known.
- When the helper is killed with SIGKILL, launchd ends its restic with it. restic's lock stays in the repository.
- Loading a job file starts nothing.

**restic**
- With `--json` into a pipe and `RESTIC_PROGRESS_FPS=1`, restic prints one status line a second.
- `restic unlock` removes the lock of a restic that was killed, and leaves the lock of one that is alive.
- While another restic holds an exclusive lock, a backup with `--retry-lock` waits, and goes on when the lock is released. If the lock stays, it ends with exit code 11 when the wait is over.
- A destination that isn't reached: restic tries again for about 15 minutes, then ends with exit code 1.

**The build**
- Xcode builds and signs the app with the self-signed certificate, from a project that XcodeGen generated.
- XcodeGen links the local package `Core/` into both targets, and `xcodebuild -target` builds it.
- After a build that was signed another way, Xcode signs the helper again but doesn't copy it into the app again: the app keeps the helper with the old signature. From an empty build folder both are signed alike.

## The repo

```
project.yml                 XcodeGen's spec. The .xcodeproj is generated from it and ignored by git
App/                        the menu bar item (SwiftUI): the scenes, the model that reads, the menu, two windows,
                            the notifications, opening at login, the log
Helper/                     resticbar-helper: reads its arguments, calls ResticBarCore
Core/                       the Swift package ResticBarCore
  Package.swift
  Sources/ResticBarCore/
  Tests/ResticBarCoreTests/
    Fixtures/               recorded restic output
    fake-restic             the stand-in for restic
scripts/
  record-fixtures.sh        makes a folder of made-up files and records restic's output over it
docs/
```

## Build and signing

- `xcodegen generate` writes `ResticBar.xcodeproj` from `project.yml`. `xcodebuild` builds it. Nothing else puts the bundle together.
- Two targets:
  - `ResticBar`, an application, bundle identifier `io.github.andyattebery.resticbar`, with `LSUIElement` set, so it has no Dock icon.
  - `resticbar-helper`, a command-line tool, signed under the identifier `io.github.andyattebery.resticbar.helper`. The app target embeds it into `Contents/MacOS` (in XcodeGen: a target dependency with `embed: true`, `link: false`, `copy: {destination: executables}`).
- Both are signed with `--timestamp=none`, and the helper also with `-i $(PRODUCT_BUNDLE_IDENTIFIER)`, because Xcode would otherwise sign a tool under its file name.
- Both link `ResticBarCore`, the local package in `Core/`.
- **No third-party packages.** The helper reads its few arguments itself.
- **Swift's language mode is 5,** in the package (`swift-tools-version: 5.9`) and in both targets (`SWIFT_VERSION: "5.0"`).
- **The version** is `MARKETING_VERSION` in `project.yml` and the constant in `Core/Sources/ResticBarCore/Version.swift`. A test fails when the two differ.
- **The certificate is not in the repo's files.** `project.yml` signs ad hoc (`CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual`), which is enough to compile. Whoever installs the app passes their own certificate to the build:
  ```
  xcodegen generate
  rm -rf build
  xcodebuild -project ResticBar.xcodeproj -target ResticBar -configuration Release \
    CODE_SIGN_IDENTITY="<name of your certificate>" SYMROOT="$PWD/build" OBJROOT="$PWD/build/obj" build
  ```
  A self-signed certificate for code signing is enough. An ad hoc signature isn't: Apple's TN3127 says macOS can't track ad hoc signed code across versions, so the grant wouldn't carry over to the next build.
- **A build with a certificate starts from an empty build folder,** hence the `rm -rf build`. Otherwise the app can keep a helper that an earlier build signed another way, and macOS then doesn't count the helper as the app.
- **An installer unloads the jobs before it replaces the app, and loads them after** (`resticbar-helper jobs unload` of the old app, then `jobs load` of the new one). Otherwise launchd refuses the first start of each job ("What has been shown to work"), and `jobs load` alone doesn't help: the job files don't change, so it leaves loaded jobs alone.
- **An installer checks both signatures,** the app's and that of the helper inside it:
  ```
  codesign --verify --strict -R='identifier "io.github.andyattebery.resticbar.helper" and certificate leaf = H"<the certificate's SHA-1>"' \
    build/Release/ResticBar.app/Contents/MacOS/resticbar-helper
  ```
- If `xcode-select -p` doesn't point at Xcode, the commands need `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- The lowest supported macOS is 26.0.
- The app isn't sandboxed: it starts restic, which reads the whole home folder.
- `swift test --package-path Core` builds into `Core/.build/`, which git ignores, as it ignores `build/` and `ResticBar.xcodeproj`.

## Files on the Mac

| Path | What | Who writes it |
|---|---|---|
| `/Applications/ResticBar.app` | the app. Any other folder works too | the installer |
| `~/Library/Application Support/ResticBar/settings.json` | the settings | the installer |
| `~/Library/Application Support/ResticBar/state/` | what the two programs tell each other | both, see "The state files" |
| `~/Library/LaunchAgents/io.github.andyattebery.resticbar.backup.<set>.plist` | one launchd job for each set | the helper, from the settings |
| `~/Library/Logs/ResticBar/resticbar.log` | one line for each thing the helper does, and what restic printed that isn't JSON | the helper |
| `~/Library/Logs/ResticBar/launchd-<set>.log` | what the helper prints if it crashes. Empty otherwise | launchd |
| wherever the settings say | the repository's address, its password, the services' keys, each in a file of its own | the installer |

A line of the log is `<time, ISO 8601, UTC> <set, or - > <text>`. The log is cut at 5 MB: the full file becomes `resticbar.log.1`, and the one before it is deleted.

The menu bar item keeps no file. It writes what it does to macOS's own log, under the subsystem `io.github.andyattebery.resticbar`: `log show --predicate 'subsystem == "io.github.andyattebery.resticbar"'`.

## The settings file

JSON, because Swift reads and writes it without a package and any installer can write it. A path may start with `~/`. Every name below is made up.

```json
{
  "version": 1,
  "restic": "/opt/homebrew/bin/restic",
  "repository": {
    "addressFile": "~/Library/Application Support/ResticBar/secrets/repository",
    "passwordFile": "~/Library/Application Support/ResticBar/secrets/password",
    "host": "example-mac",
    "lockWaitMinutes": 360
  },
  "sets": [
    {
      "name": "home",
      "title": "Home",
      "paths": ["~"],
      "excludeFiles": ["~/Library/Application Support/ResticBar/excludes"],
      "skipCloudOnlyFiles": true,
      "schedule": [{"minute": 0}]
    },
    {
      "name": "containers",
      "title": "Containers",
      "paths": ["~/Library/Containers"],
      "excludeFiles": [],
      "skipCloudOnlyFiles": true,
      "schedule": [{"hour": 12, "minute": 30}]
    }
  ],
  "pauseChoicesDays": [1, 3, 7],
  "openAtLogin": true,
  "healthchecks": {
    "url": "https://healthchecks.example.com",
    "apiKeyFile": "~/Library/Application Support/ResticBar/secrets/healthchecks-key",
    "checks": ["nightly-prune", "restore-test", "full-read"]
  },
  "grafana": {
    "url": "https://grafana.example.com",
    "tokenFile": "~/Library/Application Support/ResticBar/secrets/grafana-token",
    "matchers": [{"name": "alertname", "value": "no-new-backups", "isRegex": false, "isEqual": true}],
    "silenceMarginMinutes": 120
  },
  "pushover": {
    "tokenFile": "~/Library/Application Support/ResticBar/secrets/pushover-token",
    "userKeyFile": "~/Library/Application Support/ResticBar/secrets/pushover-user"
  }
}
```

- `repository.addressFile` holds what restic takes as `--repository-file`. The address is in a file because it can hold a login.
- `host` is the name the backups are stored under. It is fixed, because a Mac's own name can change with its network, and restic finds the last backup by this name.
- `lockWaitMinutes` is how long a backup waits while the repository is locked. 0 means it doesn't wait.
- A set's `name` is small letters, digits and hyphens. It is part of the launchd job's label and of file names. `title` is what the menu shows.
- A set's `schedule` is a list of entries with any of `minute` (0 to 59), `hour` (0 to 23), `day` (1 to 31), `weekday` (0 to 7) and `month` (1 to 12). One that is left out means "every". They become launchd's `StartCalendarInterval`, whose keys are the same words with a capital letter.
- `healthchecks.checks` are the names of the checks, as Healthchecks shows them. The services' addresses are `http` or `https`.
- **Every key the example shows has to be there,** with these exceptions: `healthchecks`, `grafana` and `pushover` can each be left out, which switches that feature off; `pauseChoicesDays` defaults to 1, 3 and 7, `openAtLogin` to true. Inside a service that is named, every key is required too.
- **A key the app doesn't know is a mistake.** So a misspelt `excludeFiles` is reported, and nothing is backed up without the list.
- `Settings` reads the file and checks all of it before anything is used: the keys and their kinds, the ranges above, that `version` is 1, that every path exists (restic, the repository's two files, each exclude file, each path of a set, each key file of a service that is named), that restic can be run, that every set has a path and a schedule entry, and that no two sets share a name. One mistake makes the whole file wrong, and every mistake is listed. `resticbar-helper check-settings` prints them, one on a line.

## The helper's commands

```
resticbar-helper run <set>            what launchd starts: one backup of one set
resticbar-helper restic <arguments…>  restic with the repository and the password from the settings
resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
resticbar-helper jobs write           writes one job file for each set, from the settings
resticbar-helper jobs load            loads the job files into launchd
resticbar-helper jobs unload          unloads them
resticbar-helper jobs status          for each job: its file, whether it is loaded, and what macOS says
resticbar-helper check-settings       says what is wrong with the settings file
resticbar-helper version
```

A line of `jobs status` is `<label>: file there, loaded, macOS: enabled`. macOS's word is one of `enabled`, `requires approval` (the owner switched the job off in System Settings), `not registered`, `not found`, `unknown`.

Started in a terminal, the helper has the terminal's permissions, not the app's. That is enough for `restic`, `snapshots` and `jobs`, which read no protected folder. `run` is for launchd: in a terminal without Full Disk Access it reports the access as missing.

`restic <arguments…>` puts `--repository-file` and `--password-file` in front of the arguments and adds nothing else, so a command that should see only this Mac's backups names the host itself. Ctrl-C is restic's to handle: the helper waits for it.

**What the helper exits with**

| Exit code | When |
|---|---|
| 0 | the command did its work. For `run`: the backup ended `ok`, was cancelled, or its set was being worked on already |
| restic's own | `run` when restic failed, and `restic` and `snapshots` always. 1 if a signal ended restic |
| 40 | `run` without Full Disk Access |
| 41 | the settings are wrong, or have no set of the name `run` was given |
| 64 | a wrong call. The usage is printed |

78 isn't used: launchd itself reports it for a job it couldn't start.

## The launchd jobs

The helper writes the job files itself, so the schedule has one source, the settings. An installer runs `jobs write`, then `jobs load`.

Each job file has:
- `Label`: `io.github.andyattebery.resticbar.backup.<set>`.
- `AssociatedBundleIdentifiers`: `io.github.andyattebery.resticbar`. This is what makes macOS count the job as the app's.
- `ProgramArguments`: the helper's own full path, `run`, the set's name.
- `StartCalendarInterval`: the set's `schedule`.
- `ExitTimeOut`: 60, so restic has time to stop cleanly before launchd kills the job.
- `StandardOutPath` and `StandardErrorPath`: the full path of `launchd-<set>.log` in the log folder. launchd takes no `~`.
- No `ProcessType`. Without the key restic works at full speed; `Background` makes it about five times slower ("What has been shown to work").

How the commands treat them:
- `jobs write` makes the log folder and the state folder if they aren't there: launchd writes each job's own log file into the log folder before the helper runs. It replaces a job file only when its content would change. A job file with the app's label whose set is gone from the settings is unloaded and deleted.
- `jobs load` loads what isn't loaded (`launchctl bootstrap gui/<uid> <file>`). A loaded job whose file changed is unloaded and loaded again, which stops a run in progress. An unchanged one is left alone. To tell the two apart, `jobs load` keeps `state/jobs.json`: for each label, the SHA-256 of the job file it loaded. A loaded job without an entry there counts as changed.
- `jobs unload` unloads every job of the settings that is loaded (`launchctl bootout gui/<uid>/<label>`).
- No job has `RunAtLoad`: loading never starts a backup.
- launchd is asked through `/bin/launchctl`, and only its exit code is used.

## A run, step by step

`resticbar-helper run <set>`, in `BackupRun`. A name that isn't small letters, digits and hyphens is a wrong call: nothing is written.

1. **The set's lock.** Take a lock on `state/run-<set>.lock` (`flock`), trying for up to 2 seconds, and hold it to the end. If another process keeps it that long, the set is being worked on already: exit 0. The 2 seconds are for the menu bar item, which takes this lock for an instant to see whether a helper is alive: a start in that instant must not be skipped. The kernel drops a lock when its process ends, however it ends, so none can be left behind.
2. **Settings.** Read and check them. If that fails, the outcome is `bad-settings`, with what is wrong as its message: go to steps 11 and 12, and step 13 is left out. If the settings are right and have no set of this name, the log says so, the set's lock file is deleted, and the helper exits 41: there is no set to write a result for.
3. **Pause.** *Not built.* If a pause is on: make sure Grafana's silence is set (below), and exit 0. If a pause has run out: clear it, ask launchd to start every other set (`launchctl kickstart`), and go on.
4. **A run that died.** If `state/run-<set>.json` is there, its writer is gone, since this process holds the set's lock. Write it as the set's last result with the outcome `interrupted`, its start kept and its end the time it was found, note it in the log, and delete the file.
5. **One at a time.** Write `state/run-<set>.json` with `waiting`. Take the lock on `state/run.lock`, trying five times a second for as long as another set holds it. Then write `running`: what comes before restic's backup is part of the run, and a set that is alone must not show as waiting.
6. **Full Disk Access.** Try to list `~/Library/Safari`, which macOS protects. If that is refused, the outcome is `no-full-disk-access`: go to step 11, and restic isn't started for the backup. If the folder doesn't exist, go on.
7. **Awake.** If the Mac is on mains power, hold a power assertion named `ResticBar backup` that prevents idle sleep until the run ends. It doesn't prevent sleep when the lid closes.
8. **Stale locks.** `restic unlock`. It removes only locks that restic itself counts as stale: older than 30 minutes, or made on this Mac by a process that is gone. What it prints goes to the log. If it fails, go on: the backup will say why.
9. **The backup.** Start restic (below), read its output line by line, and write `state/run-<set>.json` with `running` and restic's last status, at most twice a second.
10. **The outcome.** Turn restic's exit code into an outcome (below).
11. **The result.** Write `state/last-<set>.json`, delete `state/run-<set>.json`, and let go of the lock on `state/run.lock`.
12. **Alerts.** `AlertPolicy` decides whether this result is news, and if so adds a message for the owner (below). The Pushover message isn't built.
13. **The newest backups.** Ask the repository for its newest backup of each set (`restic snapshots --json --latest 1`), and write `state/repository.json`. If that fails, the file keeps what it had, and notes when the asking failed. This runs after every outcome but `bad-settings` and `cancelled`, so also without Full Disk Access: asking the repository reads no protected folder.

**A signal.** On SIGTERM or SIGINT from step 5 on: if restic runs, send it SIGINT and wait for it. A run that waits for its turn gives up. The outcome is `cancelled`. Step 11 follows, step 12 finds nothing to report, and step 13 is left out. A backup that had already ended well stays `ok`. One exception: when the helper's input is a terminal, SIGINT isn't passed on, because Ctrl-C has reached restic already.

## restic

Only the helper starts restic, and only `ResticCommand` builds its arguments.

```
restic backup --json --repository-file <file> --password-file <file> --host <host>
       [--retry-lock <minutes>m] [--exclude-file <file>]… [--exclude-cloud-files] <path>…
restic unlock --repository-file <file> --password-file <file>
restic snapshots --json [--latest 1] --repository-file <file> --password-file <file> --host <host>
restic --repository-file <file> --password-file <file> <the owner's own arguments…>
```

The backup runs with `RESTIC_PROGRESS_FPS=1` in its environment, which gives one status line a second.

**Its output,** read by `ResticOutput`.
- On stdout, one JSON object in each line: `status` lines while it runs (`percent_done`, `seconds_remaining`, `bytes_done`, `total_bytes`, `files_done`, `total_files`, `error_count`) and one `summary` at the end (`snapshot_id`, `files_new`, `files_changed`, `data_added`, `total_files_processed`, `total_bytes_processed`, `total_duration`). restic leaves a field out when it holds 0, so a missing number counts as 0.
- On stderr: an `error` line for each item it couldn't read (`item`, and the reason under `error.message`), and as its last line after anything but a good run one `exit_error` line (`code`, `message`). That includes exit code 3, where the summary with a snapshot id comes all the same.
- A line that isn't JSON goes to the log. With `--json`, restic prints no line while it waits for a lock. While it can't reach the destination it prints one such line for each try.
- JSON of another kind, and fields this app doesn't use, are passed over.

**Its exit code,** turned into an outcome by `Outcome`:

| Exit code | Outcome | A failure | What the menu says |
|---|---|---|---|
| 0 | `ok` | no | |
| 3 | `unreadable` | yes | how many files couldn't be read, with their names behind "Show…". restic stored a backup of the rest |
| 10 | `no-repository` | yes | no repository at the address |
| 11 | `locked` | yes | the repository stayed locked for the whole wait |
| 12 | `wrong-password` | yes | the repository's password is wrong |
| 130 | `cancelled` | no | |
| 1, 2, any other | `failed` | yes | restic's own message, from `exit_error` |

- The outcome comes from the exit code alone. The message is the `exit_error` line's, and if restic printed none, its last line that isn't JSON.
- A destination that isn't reached ends with exit code 1, after about 15 minutes of restic's own tries. Its message says what happened.
- restic ended by a signal that the helper didn't send is `failed`, with the message "restic was ended by signal <number>".

Outcomes that don't come from restic: `no-full-disk-access` and `bad-settings` are failures. `interrupted` isn't.

## The state files

All in `~/Library/Application Support/ResticBar/state/`, all JSON, with times as ISO 8601 in UTC. A file is never changed in place: the new content is written beside it and renamed over it, so a reader never sees half a file.

| File | What it holds | Written by | Built |
|---|---|---|---|
| `run-<set>.json` | what the helper is doing for that set right now | the helper | yes |
| `last-<set>.json` | the set's last finished run | the helper | yes |
| `repository.json` | the newest backup of each set as the repository lists it, and when that was asked | the helper | yes |
| `jobs.json` | for each launchd job the helper loaded, the SHA-256 of its job file | the helper | yes |
| `alerts.json` | for each set with a failure on: since when, the worst that was reported, and the failed run's record. Not built: which Pushover messages still have to be sent | the helper | yes |
| `notifications.json` | the last 50 messages for the owner, each with a number, a time, its set, its kind, a title and a text | the helper | yes |
| `posted.json` | the number of the last message the menu bar item showed as a notification | the menu bar item | yes |
| `pause.json` | a pause: its start, its end, and the silence's identifier and state. It is there while a pause is on, and after one for as long as its silence still has to be shortened | both programs | no |

`run-<set>.json`: `phase` is `waiting` or `running`, `since` is when that phase began, and `progress` is absent until restic's first status line.
```json
{"set": "home", "started": "2026-01-05T15:00:02Z", "phase": "running", "since": "2026-01-05T15:00:04Z",
 "progress": {"percentDone": 0.42, "secondsRemaining": 180, "bytesDone": 420, "totalBytes": 1000,
              "filesDone": 4, "totalFiles": 10, "errorCount": 0}}
```

`last-<set>.json`: `resticExitCode` is absent when restic didn't run or a signal ended it, and `stored` when restic stored nothing. `unreadable.items` holds the first 500 items, `unreadable.count` how many there were in all. `lastOk` is when the set last had a run that ended `ok`: it is carried over from the file before.
```json
{"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "unreadable",
 "resticExitCode": 3, "message": "Warning: at least one source file could not be read",
 "unreadable": {"count": 2, "items": [{"item": "/private/tmp/x", "message": "open /private/tmp/x: permission denied"}]},
 "stored": {"snapshotId": "0123abcd", "filesNew": 1, "filesChanged": 2, "dataAdded": 300,
            "totalFilesProcessed": 40, "totalBytesProcessed": 4000, "totalDuration": 12.5},
 "lastOk": "2026-01-05T14:00:31Z"}
```

`repository.json`: `asked` is when the repository last answered. After an asking that failed, the file keeps its `asked` and `sets` and gains `askFailed` with that time, which the next good asking removes. A backup's set is the one whose paths equal the backup's paths. Two askings can overlap, a run's and the window's with the list: the answer to the one that began before the file's own answer came is dropped.
```json
{"asked": "2026-01-05T15:04:12Z", "sets": {"home": {"time": "2026-01-05T15:00:03Z", "snapshotId": "0123abcd"}}}
```

`alerts.json`: `since` is when the failure came on, `result` is the content of the set's `last-<set>.json` at its newest failed run, and `reported` is the worst that the owner was told: `unreadable` (a backup was stored, without some files) or `nothing-stored`.
```json
{"sets": {"home": {"since": "2026-01-05T15:04:10Z", "reported": "nothing-stored",
  "result": {"set": "home", "started": "2026-01-05T15:00:02Z", "ended": "2026-01-05T15:04:10Z", "outcome": "locked",
             "resticExitCode": 11, "message": "unable to create lock in backend", "unreadable": {"count": 0, "items": []}}}}}
```

`notifications.json`: a message's `number` is one above the highest in the file, and 1 in a new file. `kind` is `failure` or `good-again`.
```json
{"messages": [{"number": 7, "time": "2026-01-05T15:04:10Z", "set": "home", "kind": "failure",
               "title": "Backup failed: Home", "text": "The repository stayed locked for the whole wait. Nothing was backed up."}]}
```

`posted.json`: `{"number": 7}`. A number above the highest in `notifications.json` counts for nothing: that file was lost and its numbers began again.

Three more files are empty and exist to be locked with `flock`:
- `run-<set>.lock`: held by the helper for as long as it works on the set. The menu bar item asks whether it is held (`FileLock.isHeld`: it makes no file, and lets go at once if it gets the lock). Held with a `run-<set>.json`: the run is live. Not held: a `run-<set>.json` is left over from a killed run; it isn't shown, and the helper's next run records it as interrupted. Held without a `run-<set>.json`: the helper is at its very start, or has written its result and is still asking the repository.
- `run.lock`: held by the one helper that may run restic now.
- `.lock`: held for a moment around every change to a file that more than one process writes: `repository.json`, `alerts.json` and `notifications.json`, which the helpers of two sets can write at the same time, and later `pause.json`. A helper waits for it for 30 seconds at most, then notes that in the log and goes on without it: a helper that never ends is never started again.

## The menu bar item

SwiftUI's `MenuBarExtra` in its window style, so the status can change while it is open, with two windows behind it. Everything it decides is in `ResticBarCore` and has tests; `App/` reads, draws and asks macOS.

**What it starts:** `launchctl`, and `resticbar-helper snapshots` for the window with the backups. Never restic.

**Reading.** `StatusModel` keeps a `StatusInputs`, read by `StatusReader`:
- everything, on a queue of its own: at its start, every 30 seconds, when the menu opens, and after an action. That is the settings (read and checked as the helper does), each set's job (`launchctl print` for loaded, `SMAppService.statusForLegacyPlist(at:)` for macOS's word), and the state files;
- only the state files, whenever the state folder changes (a `DispatchSource` on the folder): the helper renames each new file into it.
- The live runs come from the folder's own `run-<set>.json` files, each checked against its set's lock, so a run is found also when the settings are wrong or no longer have its set.

**What the menu shows,** made by `MenuState.make` from the inputs alone:

| Part | Rule |
|---|---|
| A live run's title | the `title` of the settings' set of that name. With wrong settings, or for a set the settings don't have: the set's name |
| The icon | backing up, if there is a live run; else a problem, if the list of problems isn't empty; else idle. Paused isn't built |
| The first line | a run that says `running`, with a status from restic: `Backing up <Title>: 42%`, and `, about 3 minutes left` when restic gives a time left above 0. Without a status yet: `Backing up <Title>: starting`. No run says `running` and at least one says `waiting`: `<Title> waits for its turn`, for the first of them in the settings' order. No live run, and a helper alive for a set: `<Title>: finishing its last run`. Else no first line |
| A set's line | `<Title>: <time>`. The time is the set's in `repository.json`. If `repository.json` has `askFailed`, and the set's `lastOk` in `last-<set>.json` is newer than `asked`: `lastOk`, followed by ` (this Mac's record)`. No time: `no backup yet`. A set that waits while another runs gets ` · waits for its turn` |
| A time | the same day `today 15:00`, the day before `yesterday 15:00`, two to six days before the weekday, older `5 Jan 2026 15:00`. English, 24 hours |
| The problems, in this order | 1. The settings are wrong: `The settings file is wrong`. It is then the only problem, and there are no lines for sets. 2. A set's job has macOS's word `requiresApproval`: one line for the app, `ResticBar's background activity is switched off in System Settings`, with "Open…" (`SMAppService.openSystemSettingsLoginItems()`). 3. For each set whose job isn't loaded or has no file, unless rule 2 holds for it: `<Title> isn't scheduled`. 4. For each set of the settings with a failure on in `alerts.json`, but not one whose record's outcome is `bad-settings`: `<Title>: <the words below>` |
| A problem's detail | behind "Show…", in a window: the whole of what is wrong, since when, the last try, and the unreadable items with their reasons |
| The plain lines | never a problem for the icon: `Notifications are switched off for ResticBar`; `ResticBar couldn't be set to open at login: <the error>`; `<Title> couldn't be started`; `<Title> didn't start. Click "Back Up Now" again.` |
| The action | a live run: `Cancel Backup`, also with wrong settings. Else `Back Up Now`, which can be clicked when the settings are right, at least one job is loaded, and no helper is finishing |

**The actions,** in `Actions`:
- **Back Up Now:** `launchctl kickstart gui/<uid>/<label>` for every set whose job is loaded, in the settings' order. They queue on `run.lock`. Five seconds later the menu bar item looks whether each set it started shows a sign of it: a run, a helper alive, or a result since the click. If not, it says so in a plain line: launchd can exit 0 and still not launch the helper.
- **Cancel Backup:** `launchctl kill SIGTERM gui/<uid>/<label>` for every live run, by the set's name in its file's name. It reaches runs that launchd started.

**Backups…:** a window that starts `resticbar-helper snapshots` from the app's own bundle, off the main thread, and shows `BackupList`'s rows: time, the set's title or the backup's paths, files, size, what was added, and the short identifier, newest first. Exit code 11 is shown as "the repository is locked right now", anything else in restic's own words. restic can take about 15 minutes to give up on a destination; the window waits with it.

**Notifications.** At its start the menu bar item asks macOS for the permission, with the standard sound. Whenever it has read the state, and only if notifications are allowed, it shows what `OwnerMessages.toShow()` gives, then writes the newest number to `posted.json`: of the entries of `notifications.json` above that number, the newest of each set. So after being quit for a while it doesn't show every message it missed. Not allowed: nothing is shown, `posted.json` is left alone, and the menu has its plain line.

**Open at login.** With `openAtLogin` true and a status of not registered, `SMAppService.mainApp.register()`. With false, `unregister()`. A status of `requiresApproval` while the settings say true means the owner switched it off in System Settings: that stands, and nothing registers it again.

**Its log.** One line in macOS's log for: its start, the permission's answer, each message shown, each action, each change of the login item, and the menu's words whenever they change (`menu: <icon> | <the sets' lines> | <the problems> | <the plain lines> | <the action>`, without the first line and its percentage).

**Not built:** the rows for the pause and for the server's side, the paused icon, and the Healthchecks client. The design for the last: when the menu opens, and every 15 minutes, `HealthchecksClient` asks `GET <url>/api/v3/checks/` with the read-only key in the header `X-Api-Key`, and keeps the checks whose `name` the settings list: their `status` and `last_ping`. A check that is `down` is a problem for the icon.

## Pause, and the silence in Grafana

*Not built.* The design:

`Pause` in the core is used by both programs, always under the lock on `state/.lock`. A pause is on while `pause.json` has an end that is still ahead and no mark that it was ended.

- **Starting a pause** (the menu bar item): write `pause.json` with the end time, then set the silence.
- **The silence:** `GrafanaClient` sends `POST <url>/api/alertmanager/grafana/api/v2/silences` with the matchers from the settings, from now until the pause's end plus `silenceMarginMinutes`. The identifier it returns goes into `pause.json`.
- **If that fails:** `pause.json` says the silence is still to be set, and the menu says that the alert isn't silenced. The menu bar item tries again every 30 seconds while it runs, and the helper tries at every scheduled start.
- **While a pause is on,** `resticbar-helper run` exits at once. launchd keeps starting it on schedule, which costs nothing and needs no job to be unloaded.
- **Ending it by hand** (the menu bar item): mark the pause as ended in `pause.json`, and start every set. Then shorten the silence: make a new one from now until now plus the margin, and delete the old one (`DELETE …/silence/<identifier>`). When both worked, delete `pause.json`. If one fails, `pause.json` stays, both programs try again as above, and they stop trying once the old silence's own end has passed.
- **Ending by itself:** whoever notices first deletes `pause.json` and starts every set. That is the menu bar item, within 30 seconds, or the helper at the next scheduled start. The silence already ends at the right time.

## Alerts

`AlertPolicy.record` runs after a run's result is written (step 12), under the lock on `state/.lock`, and keeps `alerts.json`:

| The run's outcome | A failure is on for the set | What happens |
|---|---|---|
| a failure | no | the failure is on from now, with the run's result as its record, and `reported` is `unreadable` or `nothing-stored`, by this run. One message, kind `failure` |
| a failure | yes | the record becomes this run's. No message, with the exception of the next row |
| a failure that stored nothing | yes, and its `reported` is `unreadable` | the record becomes this run's, and `reported` becomes `nothing-stored`. One message, kind `failure`. So this happens once while a failure is on |
| `ok` | yes | the failure is cleared. One message, kind `good-again` |
| `ok` | no | nothing |
| `cancelled`, `interrupted` | either | nothing |

A failure is any outcome that the table under "restic" marks as one, and `no-full-disk-access` and `bad-settings`. "Stored nothing" is any of them but `unreadable`. After wrong settings the message's title has the set's name, since the settings can't say its title.

**The words,** in `ProblemText`, for the messages and for the menu:

| Outcome | In the menu, after "<Title>: " | The message's text |
|---|---|---|
| `unreadable` | `2 files couldn't be read` | `2 files couldn't be read. A backup of everything else was stored.` |
| `locked` | `the repository stayed locked` | `The repository stayed locked for the whole wait. Nothing was backed up.` |
| `wrong-password` | `the repository's password is wrong` | `The repository's password is wrong. Nothing was backed up.` |
| `no-repository` | `no repository at the address` | `There is no repository at the address. Nothing was backed up.` |
| `failed` | `the backup failed` | the first line of restic's message, cut at 200 characters. Without one: `restic ended with exit code <n>.` |
| `no-full-disk-access` | `no Full Disk Access` | `ResticBar has no Full Disk Access, so restic wasn't started. Grant it in System Settings > Privacy & Security > Full Disk Access.` |
| `bad-settings` | not shown for a set: the menu has one line of its own for the settings | `The settings file is wrong: <the first problem>`, and ` (and <n> more)` |

A message's title is `Backup failed: <Title>`, or `Backing up again: <Title>`, whose text says since when the set had failed.

A message is two things:
- an entry in `notifications.json`, which the menu bar item shows as a macOS notification. Built.
- *Not built:* the Pushover message, which the helper sends itself: `PushoverClient`, one `POST https://api.pushover.net/1/messages.json` with `token`, `user`, `title` and `message`. So the phone gets it whether or not the menu bar item runs. If sending fails, `alerts.json` keeps the message as still to be sent, and the helper tries again at the set's next run. With the outcome `bad-settings` it isn't sent: the Pushover keys are named in the settings.

## Tests

- **`swift test --package-path Core`** runs everything that needs no permission and no network, with XCTest:
  - `ResticOutput` against recorded output in `Fixtures/`, one recording for each outcome in the table above;
  - `ResticCommand`, `Settings`, `Outcome`, `Snapshots`, the state files, the lock, the log and the job files as plain input and output, the job files against a stand-in for launchd;
  - `BackupRun` from start to end, and the commands `restic` and `snapshots`, against `fake-restic`;
  - `AlertPolicy` row by row, and `ProblemText`, `OwnerMessages` and `TimeText` as plain input and output;
  - `StatusReader` against a temporary state folder, with a test holding a set's lock for a live run;
  - `MenuState.make` rule by rule, `Actions` against a stand-in for launchd, `BackupList` against a recorded list, and that macOS has each symbol the menu bar item uses.
- **`fake-restic`** is a script that a test copies to a temporary folder as `restic`, with files beside it. For the restic command it is called with (`backup`, `unlock`, `snapshots`, or `other`) it prints `<command>.stdout` and `<command>.stderr`, and exits with the number in `<command>.exit`. It appends every call's arguments to `calls.log`. If `<command>.hold` exists it prints one line, waits for SIGINT and exits 130. If `<command>.kill` exists it ends itself with SIGKILL.
- **`scripts/record-fixtures.sh`** makes the recordings. It builds a folder of made-up files under `/private/tmp/resticbar-fixtures`, throwaway repositories beside it, and runs the real restic over it with the host name `example-mac`, once for each case, insisting on each case's exit code. In what restic printed it replaces the name of the user who ran it with `alex` and the Mac's own names with `example-mac`, and it copies nothing into `Fixtures/` if a recording still names the machine. No recording comes from a real folder. Its last case, a destination that isn't reached, takes about 15 minutes.
- **A test fails if a file in `Fixtures/` holds a home folder's path.**
- **A test that has never failed proves nothing.** A new test is seen to fail once, with the code it tests broken, before it counts.
- **By hand, before a real repository:** the built helper, signed with a certificate, started by launchd from the job files it wrote, against a throwaway repository: without the grant, a good backup, a start by the schedule, two sets at once, a cancel, a killed helper, a killed restic, a lock that is released and one that stays, an unreadable file, a wrong password, no repository, wrong settings, and a restore with `resticbar-helper restic`.
- **By hand, the menu bar item:** the built app, signed with a certificate, with throwaway settings and made-up state files for each kind of problem: the first start with macOS's question about notifications, a failure and a good-again notification, a backup with its percentage, a cancel, each problem's line and "Show…", the window with the backups, wrong settings, unloaded jobs, a job switched off and on in System Settings, a quit during a backup, and `openAtLogin` set to false.
- Nothing in `App/` has a unit test: what it decides is in `ResticBarCore`.
- Not built, so not tested: `Pause`, and the three web clients against a stand-in for the network.

## Not run yet

Each row is something the design assumes. Whoever builds on a row tests it first.

| The design assumes | Tested when | If it doesn't hold |
|---|---|---|
| The helper, started by launchd, can ask launchd to start another job with `launchctl kickstart` | the pause is built | after a pause each set waits for its own next scheduled start |
| The menu bar item, registered with `SMAppService.mainApp.register()`, opens at the next login | the owner logs in again | a launchd job file with `RunAtLoad` that starts the menu bar item |
| Switching off the app's own entry in the Background App Activity list, the one named after the app, leaves the backups' jobs alone | someone tries it | the menu's line about background activity also has to look at that entry |
| The first start of a job is refused only when the app was replaced while the job was loaded | an installer replaces the app | the installer starts each job once after an install and looks whether it ran |
| A job file with `ProcessType` `Standard` lets restic work at full speed, as one without the key does | a job file is given that key | the key is left out |
| A backup to a repository over a network is as fast from launchd as from a shell | the app backs up to a real repository | the job files set `ProcessType` to `Interactive` |
| Full Disk Access granted afresh on macOS 27.3, where an app signed with a self-signed certificate goes through System Settings' longer steps ("Bypass System Protections") | that macOS is installed | not known |
