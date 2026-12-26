# ResticBar: how the code is built

What the app does is in [SPEC.md](SPEC.md). This document says how. It was written before the code.

## Status: design only, no code yet

Every part below is a design. "What has been shown to work" lists what has run on a Mac, and "Not run yet" lists what the design assumes without having run it.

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
- **One shared library,** `ResticBarCore`, holds everything that can be tested without macOS's permissions: the settings, restic's arguments and output, the state, the pause, the three web clients.

## Two programs

A menu bar item can be quit, and a backup must not stop with it. So what runs restic is a program of its own, started by launchd. It is inside the app's bundle because macOS then counts it as the app: Full Disk Access is granted to `ResticBar`, once, and the helper has it.

The helper never replaces itself with restic. It starts restic as a child and waits, so that macOS keeps checking the helper, and restic inherits the access.

## What has been shown to work

On macOS 27.2 with Xcode 27.3 and a self-signed code-signing certificate, with a throwaway app of the same shape:

- Xcode builds and signs the app with the self-signed certificate, from a project that XcodeGen generated.
- A program in the app's `Contents/MacOS`, started by launchd from a job file in `~/Library/LaunchAgents` that names the app in `AssociatedBundleIdentifiers`, has the app's Full Disk Access. Before the grant it was refused. After the grant was removed it was refused again.
- restic started by that program inherits the access.
- The access lasts through a different version of restic, and through a rebuild of the app.
- After a refused run, macOS lists the app by itself under Full Disk Access, switched off. Switching that entry on is the grant.
- The job shows in System Settings' Background App Activity list under the app's name.
- `tccutil reset SystemPolicyAllFiles <bundle identifier>` removes the grant.

Every start in that test was a `launchctl kickstart`. None was made by a schedule.

## The repo

```
project.yml                 XcodeGen's spec. The .xcodeproj is generated from it and ignored by git
App/                        the menu bar item (SwiftUI)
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
- **The certificate is not in the repo's files.** `project.yml` signs ad hoc (`CODE_SIGN_IDENTITY: "-"`, `CODE_SIGN_STYLE: Manual`), which is enough to compile. Whoever installs the app passes their own certificate to the build:
  ```
  xcodegen generate
  xcodebuild -project ResticBar.xcodeproj -target ResticBar -configuration Release \
    CODE_SIGN_IDENTITY="<name of your certificate>" SYMROOT=build OBJROOT=build/obj build
  ```
  A self-signed certificate for code signing is enough. An ad hoc signature isn't: Apple's TN3127 says macOS can't track ad hoc signed code across versions, so the grant wouldn't carry over to the next build.
- If `xcode-select -p` doesn't point at Xcode, the commands need `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- The lowest supported macOS is 26.0.
- The app isn't sandboxed: it starts restic, which reads the whole home folder.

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

The log is cut at 5 MB: the full file becomes `resticbar.log.1`, and the one before it is deleted.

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
- A set's `name` is small letters, digits and hyphens. It is part of the launchd job's label and of file names. `title` is what the menu shows.
- A set's `schedule` is a list of entries with any of `minute`, `hour`, `day`, `weekday` and `month`. One that is left out means "every". They become launchd's `StartCalendarInterval`, whose keys are the same words with a capital letter.
- `healthchecks.checks` are the names of the checks, as Healthchecks shows them.
- `healthchecks`, `grafana` and `pushover` can each be left out, which switches that feature off. `pauseChoicesDays` defaults to 1, 3 and 7, `openAtLogin` to true.
- `Settings` reads the file and checks all of it before anything is used: every path exists, every set has a path and a schedule, no two sets share a name. One mistake makes the whole file wrong. `resticbar-helper check-settings` prints what is wrong and exits 0 only when nothing is.

## The helper's commands

```
resticbar-helper run <set>            what launchd starts: one backup of one set
resticbar-helper restic <arguments…>  restic with the repository and the password from the settings
resticbar-helper snapshots            lists the backups as JSON, and refreshes state/repository.json
resticbar-helper jobs write           writes one job file for each set, from the settings
resticbar-helper jobs load            loads the job files into launchd
resticbar-helper jobs unload          unloads them
resticbar-helper jobs status          for each job: its file, whether it is loaded, whether macOS allows it
resticbar-helper check-settings       says what is wrong with the settings file
resticbar-helper version
```

Started in a terminal, the helper has the terminal's permissions, not the app's. That is enough for `restic`, `snapshots` and `jobs`, which read no protected folder. `run` is for launchd: in a terminal without Full Disk Access it reports the access as missing.

## The launchd jobs

The helper writes the job files itself, so the schedule has one source, the settings. An installer runs `jobs write`, then `jobs load`.

Each job file has:
- `Label`: `io.github.andyattebery.resticbar.backup.<set>`.
- `AssociatedBundleIdentifiers`: `io.github.andyattebery.resticbar`. This is what makes macOS count the job as the app's.
- `ProgramArguments`: the helper's own full path, `run`, the set's name.
- `StartCalendarInterval`: the set's `schedule`.
- `ExitTimeOut`: 60, so restic has time to stop cleanly before launchd kills the job.
- `StandardOutPath` and `StandardErrorPath`: the full path of `launchd-<set>.log` in the log folder. launchd takes no `~`.
- No `ProcessType` yet. Whether one is needed for restic's speed is in "Not run yet".

How the commands treat them:
- `jobs write` replaces a file only when its content would change. A job file with the app's label whose set is gone from the settings is unloaded and deleted.
- `jobs load` loads what isn't loaded (`launchctl bootstrap gui/<uid> <file>`). A loaded job whose file changed is unloaded and loaded again, which stops a run in progress. An unchanged one is left alone.
- No job has `RunAtLoad`: loading never starts a backup.

## A run, step by step

`resticbar-helper run <set>`, in `BackupRun`:

1. **The set's lock.** Take a lock on `state/run-<set>.lock` (`flock`), without waiting, and hold it to the end. If another process holds it, the set is being worked on already: exit 0. The kernel drops a lock when its process ends, however it ends, so none can be left behind.
2. **Settings.** Read and check them. If that fails, the outcome is `bad-settings`: go to step 11.
3. **Pause.** If a pause is on: make sure Grafana's silence is set (below), and exit 0. If a pause has run out: clear it, ask launchd to start every other set (`launchctl kickstart`), and go on.
4. **A run that died.** If `state/run-<set>.json` is there, its writer is gone, since this process holds the set's lock. Write it as the set's last result with the outcome `interrupted`, and delete the file.
5. **One at a time.** Write `state/run-<set>.json` with `waiting`. Take the lock on `state/run.lock`, waiting for as long as another set holds it.
6. **Full Disk Access.** Try to list `~/Library/Safari`, which macOS protects. If that is refused, the outcome is `no-full-disk-access`: go to step 11, and restic isn't started. If the folder doesn't exist, go on.
7. **Awake.** If the Mac is on mains power, hold a power assertion that prevents idle sleep until the run ends. It doesn't prevent sleep when the lid closes.
8. **Stale locks.** `restic unlock`. It removes only locks that restic itself counts as stale: older than 30 minutes, or made on this Mac by a process that is gone. If it fails, go on: the backup will say why.
9. **The backup.** Start restic (below), read its output line by line, and write `state/run-<set>.json` with `running` and restic's last status, at most once a second.
10. **The outcome.** Turn restic's exit code into an outcome (below).
11. **The result.** Write `state/last-<set>.json`, delete `state/run-<set>.json`, and let go of the lock on `state/run.lock`.
12. **Alerts.** `AlertPolicy` decides whether this result is news (below).
13. **The newest backups.** Ask the repository for its newest backup of each set, and write `state/repository.json`. If that fails, the file keeps what it had, and notes when the asking failed.

**A signal.** On SIGTERM or SIGINT from step 5 on: if restic runs, send it SIGINT and wait for it. The outcome is `cancelled`. Step 11 follows, and steps 12 and 13 are left out.

## restic

Only the helper starts restic, and only `ResticCommand` builds its arguments.

```
restic backup --json --repository-file <file> --password-file <file> --host <host>
       --retry-lock <minutes>m [--exclude-file <file>]… [--exclude-cloud-files] <path>…
restic unlock --repository-file <file> --password-file <file>
restic snapshots --json [--latest 1] --repository-file <file> --password-file <file> --host <host>
```

restic runs with `RESTIC_PROGRESS_FPS=1` in its environment, to get about one status line a second.

**Its output,** read by `ResticOutput`. On stdout, one JSON object in each line: `status` lines while it runs (`percent_done`, `seconds_remaining`, `bytes_done`, `total_bytes`, `files_done`, `total_files`, `error_count`) and one `summary` at the end (`snapshot_id`, `files_new`, `files_changed`, `data_added`, `total_files_processed`, `total_bytes_processed`). On stderr: an `error` line for each item it couldn't read (`item`, `error.message`), and after a fatal error one `exit_error` line (`code`, `message`). A line that isn't JSON goes to the log.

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

restic's list of exit codes has none for a destination that wasn't reached. That case is expected as exit code 1, with restic's message saying what happened.

Outcomes that don't come from restic: `no-full-disk-access` and `bad-settings` are failures. `interrupted` isn't.

## The state files

All in `~/Library/Application Support/ResticBar/state/`, all JSON. A file is never changed in place: the new content is written beside it and renamed over it, so a reader never sees half a file.

| File | What it holds | Written by |
|---|---|---|
| `run-<set>.json` | what the helper is doing for that set right now: `waiting` or `running`, since when, and restic's last status line | the helper |
| `last-<set>.json` | the set's last finished run: start, end, outcome, restic's message, the unreadable items (the first 500, and how many in all), what it stored, and when the set last had a run that ended `ok` | the helper |
| `alerts.json` | for each set with a failure on: since when, the failed run's record, and which messages still have to be sent | the helper |
| `notifications.json` | the last 50 messages for the owner, each with a number, a time, a title and a text | the helper |
| `posted.json` | the number of the last message the menu bar item showed as a notification | the menu bar item |
| `repository.json` | the newest backup of each set as the repository lists it, and when that was asked | the helper |
| `pause.json` | a pause: its start, its end, and the silence's identifier and state. It is there while a pause is on, and after one for as long as its silence still has to be shortened | both programs |

Three more files are empty and exist to be locked with `flock`:
- `run-<set>.lock`: held by the helper for as long as it works on the set. A reader that can take this lock knows that no helper does, and treats a `run-<set>.json` it finds as left over.
- `run.lock`: held by the one helper that may run restic now.
- `.lock`: held for a moment around every change to a file that more than one process writes. Those are `pause.json`, and `alerts.json`, `notifications.json` and `repository.json`, which the helpers of two sets can write at the same time.

## The menu bar item

- SwiftUI's `MenuBarExtra`, in its window style, so the status can change while it is open.
- `StatusModel` reads the state folder and the settings. It watches the folder for changes, and reads again every 30 seconds for what changes with time alone: a pause that ran out, "today" turning into "yesterday".
- **The icon** shows the first of these that is true:
  1. `backing up`, if a set runs or waits;
  2. `paused`, if a pause is on;
  3. `problem`, if `alerts.json` has a failure on for a set, a watched check on Healthchecks is `down`, the settings are wrong, the backups can't start, or a silence is still to be set or shortened;
  4. `idle`.
- **The line for each set:** the time of its newest backup from `repository.json`. If the last asking failed, the time from `last-<set>.json`, marked as the Mac's own record.
- **Back Up Now:** `launchctl kickstart gui/<uid>/<label>` for every set. They queue on `run.lock`.
- **Cancel Backup:** `launchctl kill SIGTERM gui/<uid>/<label>` for every set that runs or waits.
- **Pause for…** and **End Pause:** below.
- **Backups…:** a window that starts `resticbar-helper snapshots` and shows its list. A backup's set is the one whose paths equal the backup's paths.
- **Whether the backups can start.** For each set's job file: `launchctl print` says whether it is loaded, and `SMAppService.statusForLegacyPlist(at:)` says whether macOS allows it. A job that isn't loaded shows as "not scheduled". A status other than `enabled` shows as "switched off in System Settings".
- **Notifications.** At its first start the menu bar item asks macOS for permission. It shows every entry of `notifications.json` with a number above the one in `posted.json`, then writes the new number.
- **Open at login.** With `openAtLogin` true, it registers itself with `SMAppService.mainApp.register()` when it isn't registered. With false, it unregisters.
- **Healthchecks.** When the window opens, and every 15 minutes, `HealthchecksClient` asks `GET <url>/api/v3/checks/` with the read-only key in the header `X-Api-Key`, and keeps the checks whose `name` the settings list: their `status` and `last_ping`.

## Pause, and the silence in Grafana

`Pause` in the core is used by both programs, always under the lock on `state/.lock`. A pause is on while `pause.json` has an end that is still ahead and no mark that it was ended.

- **Starting a pause** (the menu bar item): write `pause.json` with the end time, then set the silence.
- **The silence:** `GrafanaClient` sends `POST <url>/api/alertmanager/grafana/api/v2/silences` with the matchers from the settings, from now until the pause's end plus `silenceMarginMinutes`. The identifier it returns goes into `pause.json`.
- **If that fails:** `pause.json` says the silence is still to be set, and the menu says that the alert isn't silenced. The menu bar item tries again every 30 seconds while it runs, and the helper tries at every scheduled start.
- **While a pause is on,** `resticbar-helper run` exits at once. launchd keeps starting it on schedule, which costs nothing and needs no job to be unloaded.
- **Ending it by hand** (the menu bar item): mark the pause as ended in `pause.json`, and start every set. Then shorten the silence: make a new one from now until now plus the margin, and delete the old one (`DELETE …/silence/<identifier>`). When both worked, delete `pause.json`. If one fails, `pause.json` stays, both programs try again as above, and they stop trying once the old silence's own end has passed.
- **Ending by itself:** whoever notices first deletes `pause.json` and starts every set. That is the menu bar item, within 30 seconds, or the helper at the next scheduled start. The silence already ends at the right time.

## Alerts

`AlertPolicy` keeps `alerts.json`:
- A failure for a set with no failure on: report it, and mark the failure as on.
- A failure while one is on: don't report it again. The record becomes the newest failure's.
- `ok` while a failure is on: report that the set is good again, and clear it.
- `cancelled` and `interrupted` change nothing.

A report is two things:
- The helper sends the Pushover message itself: `PushoverClient`, one `POST https://api.pushover.net/1/messages.json` with `token`, `user`, `title` and `message`. So the phone gets it whether or not the menu bar item runs. If sending fails, `alerts.json` keeps the message as still to be sent, and the helper tries again at the set's next run.
- It adds an entry to `notifications.json`, which the menu bar item shows as a macOS notification.

With the outcome `bad-settings`, only the second happens: the Pushover keys are named in the settings.

## Tests

- **`swift test` in `Core/`** runs everything that needs no permission and no network:
  - `ResticOutput` against recorded output in `Fixtures/`, one recording for each outcome in the table above;
  - `ResticCommand`, `Settings`, `Outcome`, `AlertPolicy`, `Pause` and the job files as plain input and output;
  - `BackupRun` from start to end against `fake-restic`, a script that prints a recording and exits with a given code;
  - the three web clients against a stand-in for the network.
- **`scripts/record-fixtures.sh`** makes the recordings. It builds a folder of made-up files under `/private/tmp/resticbar-fixtures`, a throwaway repository beside it, and runs the real restic over it with the host name `example-mac`. restic also records the name of the user who ran it, which the script replaces with `alex`. No recording comes from a real folder.
- **A test fails if a file in `Fixtures/` holds a home folder's path.**
- **By hand, before a real repository:** the built helper against a throwaway repository, started by launchd.

## Not run yet

Each row is something the design assumes. Whoever builds on a row tests it first.

| The design assumes | Tested when | If it doesn't hold |
|---|---|---|
| A start by launchd's schedule has the same Full Disk Access as a start by `launchctl kickstart` | the helper is built, before anything else | nothing known: the design depends on it |
| A job file that sets no `ProcessType` lets restic work at full speed. launchd's manual says such a job gets "light resource limits", and another restic app's notes say the type `Background` made restic about five times slower | the helper is built: one backup timed against the same backup started in a terminal | the job files set `ProcessType` to `Standard` or `Interactive`, whichever measures as fast |
| XcodeGen links the local package `Core/` into both targets | the first build | `Core/`'s sources are compiled into both targets, with a test target in the project |
| With `--json` into a pipe and `RESTIC_PROGRESS_FPS=1`, restic prints about one status line a second | the first recording | the helper already writes at most once a second; only the setting goes |
| A destination that isn't reached ends restic with exit code 1 and a message that says so | the first recording | the menu shows whatever restic printed last |
| `launchctl kill SIGTERM` reaches the helper, restic then exits with 130 and leaves no lock | the helper is built | the helper writes its process id into `run-<set>.json`, and the menu bar item signals that |
| `restic unlock` leaves the lock of a backup that still runs on the same Mac | the helper is built | `unlock` runs only when no other set runs |
| The helper, started by launchd, can ask launchd to start another job with `launchctl kickstart` | the helper is built | after a pause each set waits for its own next scheduled start |
| `statusForLegacyPlist(at:)` tells a job that was switched off in System Settings from one that is allowed, for a job file that names the app | the menu bar item is built | the menu can't say it. Then a set whose newest backup is older than two of its intervals shows as a problem |
| `SMAppService.mainApp.register()` works for an app signed with a self-signed certificate | the menu bar item is built | a launchd job file with `RunAtLoad` that starts the menu bar item |
| A notification from an app signed that way appears once the owner allowed it | the menu bar item is built | the icon and Pushover remain |
| Full Disk Access granted afresh on macOS 27.3, where an app signed with a self-signed certificate goes through System Settings' longer steps ("Bypass System Protections") | that macOS is installed | not known |
